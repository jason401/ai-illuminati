import Foundation
import ApplicationServices
import AIAccounts
import AILocalization
import AIProjects
@testable import AIChat
@testable import AIEye

// Mac hands (MacControl stage 4): the rules for one action, image pixels to screen points, the one-answer lock, which
// tools each setting offers, and the "ask" card going through the chat's approvals (so the chat, the 🔴 strip and the
// inbox show it) with no answer in time counted as no. Real clicks and typing need Accessibility: checked by hand.
final class MacHandsRef<Value> { var value: Value; init(_ value: Value) { self.value = value } }

func testMacHands() {
    // Image pixels of the newest screenshot → screen points; without one, the numbers are screen points.
    let mapping = MacControl.Mapping(origin: CGPoint(x: 100, y: 50), scale: CGSize(width: 2, height: 1.5), size: CGSize(width: 640, height: 400))
    expect(MacControl.screenPoint(10, 20, mapping) == CGPoint(x: 120, y: 80), "image pixels map to screen points")
    expect(MacControl.screenPoint(640, 400, mapping) == CGPoint(x: 1380, y: 650), "the image's far corner maps too")
    expect(MacControl.screenPoint(641, 20, mapping) == nil && MacControl.screenPoint(5, 401, mapping) == nil, "a point outside the screenshot is refused")
    expect(MacControl.screenPoint(-1, 0, mapping) == nil && MacControl.screenPoint(.nan, 1, nil) == nil, "negative or broken numbers are refused")
    expect(MacControl.screenPoint(30, 40, nil) == CGPoint(x: 30, y: 40), "without a screenshot the numbers are screen points")

    // The rules: off and own windows and password fields always refused; settings, keychain, terminals and IDEs asked even when on.
    func verdict(_ rule: CapabilityRule, _ bundle: String, own: Bool = false, secure: Bool = false, allowed: Set<String> = [], refused: Set<String> = []) -> MacControl.Verdict {
        MacControl.verdict(rule: rule, bundle: bundle, own: own, secure: secure, allowed: allowed, refused: refused)
    }
    func blocked(_ v: MacControl.Verdict) -> Bool { if case .block = v { return true }; return false }
    expect(blocked(verdict(.off, "com.apple.TextEdit")), "off refuses")
    expect(verdict(.on, "com.apple.TextEdit") == .allow && verdict(.ask, "com.apple.TextEdit") == .ask, "on allows, ask asks")
    expect(verdict(.ask, "com.apple.TextEdit", allowed: ["com.apple.TextEdit"]) == .allow, "an app allowed on a card is not asked again in the answer")
    expect(verdict(.ask, "com.apple.finder", allowed: ["com.apple.TextEdit"]) == .ask, "each app is asked once")
    expect(blocked(verdict(.on, "com.apple.TextEdit", refused: ["com.apple.TextEdit"])), "a refused app is not asked again in the answer")
    expect(blocked(verdict(.on, "local.aiilluminati", own: true)) && blocked(verdict(.on, "local.aiilluminati", own: true, allowed: ["local.aiilluminati"])),
           "AI Illuminati's own windows are refused even when on or allowed")
    expect(blocked(verdict(.on, "com.apple.Safari", secure: true)) && blocked(verdict(.on, "com.apple.Safari", secure: true, allowed: ["com.apple.Safari"])),
           "a password field is refused even when on or allowed")
    for bundle in ["com.apple.systempreferences", "com.apple.keychainaccess", "com.apple.Terminal", "com.googlecode.iterm2",
                   "com.microsoft.VSCode", "com.apple.dt.Xcode", "com.jetbrains.intellij"] {
        expect(verdict(.on, bundle) == .ask, "\(bundle) is always asked")
        expect(verdict(.on, bundle, allowed: [bundle]) == .allow, "\(bundle) allowed on its card goes on in the answer")
    }

    // One answer at a time.
    let account = Account(id: "mac-hands-\(UUID())", provider: .claude, name: "Claude (개인)")
    let first = MacControl.Session(account: account, room: UUID(), speaker: "Claude (개인)")
    let second = MacControl.Session(account: account, room: UUID(), speaker: "ChatGPT (학교)")
    let eyeScope = EyeHands.begin(room: nil, stop: {}, note: { _ in })
    let eye = MacControl.session(eyeScope)
    expect(eye?.webAccessibility == true && eye?.singlePress == true && eye?.verifiedInput == true
           && eye?.checkWindows == true && MacControl.webScopes.contains(eyeScope), "Eye opts in only for the lifetime of its session")
    EyeHands.finish(eyeScope)
    expect(!MacControl.webScopes.contains(eyeScope), "Eye stops preparing web AX immediately at finish")
    expect(!first.webAccessibility, "V1 off for chat")
    expect(!first.verifiedInput, "H2 off for chat")
    var inputTestDone = false
    Task { @MainActor in
        defer { inputTestDone = true }
        typealias Field = MacInput.Field
        func fake(_ initial: Field, secure: Bool = false, success: MacInput.Write? = nil,
                  changed: String? = nil) async -> [String] {
            var value = initial, events: [String] = [], tick = 0
            do {
                try await MacInput.insert("abc", secure: secure, read: { value }, write: { method in
                    events.append(method == .selected ? "selected" : "value")
                    return method == success
                }, pause: {
                    tick += 1
                    if tick == 4 { value.value = changed ?? initial.value }
                    if tick == 5 && success == .value { value.value = "abc" }
                }, keys: { _, chunks in events.append("keys " + chunks.joined()) })
            } catch { events.append("stop") }
            return events + [String(tick)]
        }
        let partial = Field(value: "가😀나", selection: NSRange(location: 1, length: 2))
        let full = Field(value: "가😀나", selection: NSRange(location: 0, length: 4))
        let selected = await fake(partial, success: .selected, changed: "가abc나")
        let whole = await fake(full, success: .value)
        let empty = await fake(Field(value: "", selection: nil), success: .value)
        let keys = await fake(partial)
        let secret = await fake(full, secure: true)
        let mutation = await fake(partial, changed: "other")
        let unreadable = await fake(Field(value: nil, selection: nil))
        expect(selected == ["selected", "4"], "H2 verifies delayed selection replacement, UTF-16 range")
        expect(whole == ["selected", "value", "5"] && empty == whole, "H2 whole writes only with empty or full selection")
        expect(keys == ["selected", "keys abc", "4"] && secret == ["stop", "0"] && mutation == ["selected", "stop", "4"],
               "H2 no whole write on partial selection, no password input or replay over a changed field")
        expect(unreadable == ["selected", "stop", "4"], "H2 a sent write the field cannot read back is never typed again")
        // H3: a field that ignores AX writes gets keys only, so no write is left that could not be read back.
        var noWrites: [String] = []
        try? await MacInput.insert("abc", secure: false, axWrites: false, read: { Field(value: nil, selection: nil) },
                                   write: { _ in noWrites.append("write"); return true }, pause: {},
                                   keys: { _, chunks in noWrites.append("keys " + chunks.joined()) })
        expect(noWrites == ["keys abc"], "H3 real-key fields skip AX writes")
        var secretKeys: [String] = []
        do {
            try await MacInput.insert("abc", secure: true, axWrites: false, read: { Field(value: nil, selection: nil) },
                                      write: { _ in true }, pause: {}, keys: { _, _ in secretKeys.append("keys") })
        } catch { secretKeys.append("stop") }
        expect(secretKeys == ["stop"], "H3 never types real keys into a password field")
        // H3 pasteboard: a fake board only; the user's contents come back unless someone changed the board meanwhile.
        func board(_ log: MacHandsRef<[String]>, count: MacHandsRef<Int>) -> MacInput.Board {
            MacInput.Board(count: { count.value }, save: { log.value.append("save"); return [["public.utf8-plain-text": Data("mine".utf8)]] },
                           put: { text in log.value.append("put " + text); count.value += 1; return count.value },
                           restore: { saved in log.value.append("restore \(saved.count)"); count.value += 1 })
        }
        let log = MacHandsRef<[String]>([]), count = MacHandsRef(10)
        var pending: [@MainActor () -> Void] = []
        try? MacInput.paste("long", board: board(log, count: count), press: { log.value.append("cmd+v") },
                            later: { delay, work in expect(delay == 0.6, "H3 restore about 600 ms later"); pending.append(work) })
        expect(log.value == ["save", "put long", "cmd+v"], "H3 the board is restored only after the paste key")
        pending.forEach { $0() }
        expect(log.value.last == "restore 1", "H3 an untouched board gets the user's contents back")
        let changed = MacHandsRef<[String]>([]), changedCount = MacHandsRef(3)
        pending = []
        try? MacInput.paste("long", board: board(changed, count: changedCount), press: {}, later: { _, work in pending.append(work) })
        changedCount.value += 1   // the user copied something meanwhile
        pending.forEach { $0() }
        expect(!changed.value.contains { $0.hasPrefix("restore") }, "H3 a board the user changed meanwhile is left alone")
        let failed = MacHandsRef<[String]>([])
        pending = []
        do {
            try MacInput.paste("long", board: board(failed, count: MacHandsRef(0)), press: { throw MacControl.HandError(message: "stop") },
                               later: { _, work in pending.append(work) })
        } catch { failed.value.append("stopped") }
        expect(failed.value.suffix(2) == ["restore 1", "stopped"] && pending.isEmpty, "H3 a paste stopped before the key restores at once")
        expect(MacInput.restores(now: 5, ours: 5) && !MacInput.restores(now: 6, ours: 5), "H3 restore rule by change count")
        let mixed = String(repeating: "가", count: 19) + "😀" + String(repeating: "x", count: 22)
        let family = "👨‍👩‍👧‍👦"
        expect(MacInput.chunks(String(repeating: "가", count: 18) + family).last == family, "H2 preserve joined emoji")
        let split = MacInput.chunks(mixed)
        expect(split.joined() == mixed && split.map { $0.utf16.count } == [19, 20, 4], "H2 safe Unicode events")
    }
    let inputDeadline = Date().addingTimeInterval(5)
    while !inputTestDone && Date() < inputDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    expect(inputTestDone, "H2 fake field finished")
    expect(!first.singlePress, "H1 off for chat")
    expect(!first.realKeys && !first.menuPress && !first.placeWindow && !first.reuseTabs && !first.richClicks && !first.dialogRisk,
           "H3 H6 H8 H9 H10 H14 off for chat")
    // H3: which targets get real keys, and when a long text is pasted.
    expect(MacInput.wantsRealKeys(bundle: "com.google.Chrome", url: "https://docs.google.com/document/d/1/edit", role: "AXTextArea", editable: true)
           && MacInput.wantsRealKeys(bundle: "com.apple.Safari", url: "https://acme.notion.site/x", role: "AXTextArea", editable: true)
           && MacInput.wantsRealKeys(bundle: "notion.id", url: nil, role: "AXTextArea", editable: false), "H3 Docs, Notion pages and the Notion app")
    expect(MacInput.wantsRealKeys(bundle: "com.google.Chrome", url: "https://example.com", role: "AXGroup", editable: true)
           && !MacInput.wantsRealKeys(bundle: "com.google.Chrome", url: "https://example.com", role: "AXTextField", editable: true)
           && !MacInput.wantsRealKeys(bundle: "com.apple.TextEdit", url: nil, role: "AXTextArea", editable: false)
           && !MacInput.wantsRealKeys(bundle: "com.google.Chrome", url: "https://notdocs.google.com.evil.io", role: "AXTextField", editable: true),
           "H3 a page editor that is no text control; ordinary fields and look-alike hosts keep Unicode")
    let long = String(repeating: "a", count: 121)
    expect(MacInput.keys(long, real: true) == .paste && MacInput.keys(String(long.dropFirst()), real: true) == .real
           && MacInput.keys(long + "\t", real: true) == .real && MacInput.keys(long + "\n", real: true) == .real
           && MacInput.keys(long, real: false) == .unicode, "H3 over 120 characters pasted unless it has a tab or ends with Return")
    expect(MacInput.keys(long, real: true, secretOnBoard: true) == .real && MacInput.Board.secretType == "org.nspasteboard.ConcealedType",
           "H3 a password manager's item on the pasteboard: long text is typed, the pasteboard is left alone")
    let layout: [Character: (code: Int, flags: CGEventFlags)] = ["a": (0, []), "A": (0, .maskShift), "@": (19, .maskShift)]
    expect(MacInput.strokes("aA@\n😀\t", map: layout) == [.key(0, [], "a"), .key(0, .maskShift, "A"), .key(19, .maskShift, "@"),
                                                         .returnKey, .unicode("😀"), .tab], "H3 one real key per character, Unicode for the rest")
    expect(MacInput.layoutFlags(0) == [] && MacInput.layoutFlags(2) == .maskShift && MacInput.layoutFlags(8) == .maskAlternate
           && MacInput.layoutFlags(10) == [.maskShift, .maskAlternate], "H3 layout modifier states map to event flags")
    // H10: click modifiers and counts.
    expect(MacControl.clickFlags(["cmd", "Shift"]) == [.maskCommand, .maskShift] && MacControl.clickFlags("opt+ctrl") == [.maskAlternate, .maskControl]
           && MacControl.clickFlags(nil) == [] && MacControl.clickFlags("hyper") == nil && MacControl.clickFlags(3) == nil,
           "H10 modifier names map to flags, unknown ones refused")
    let triple = try? MacControl.clickExtras(["count": 3, "modifiers": ["cmd"]])
    expect(triple?.count == 3 && triple?.flags == .maskCommand && (try? MacControl.clickExtras(["double": true]))?.count == 2
           && (try? MacControl.clickExtras(["count": 4])) == nil && (try? MacControl.clickExtras(["count": 1.5])) == nil,
           "H10 count 1 to 3, double still works")
    expect(MacControl.clickKind(right: false, count: 3, flags: []).contains("Triple") || MacControl.clickKind(right: false, count: 3, flags: []).contains("세 번"),
           "H10 triple click is named")
    expect(MacControl.clickKind(right: false, count: 1, flags: [.maskCommand, .maskShift]).hasPrefix("⇧⌘-"), "H10 modified click shows its keys")
    expect(MacControl.eyeVerbs.isDisjoint(with: Set(MacControl.tools(account).compactMap { $0["name"] as? String })) && !MacControl.verbOn("mac_menu", first) && !MacControl.verbOn("mac_hover", first)
           && !MacControl.verbOn("mac_place_window", first) && MacControl.verbOn("mac_click", first), "Eye's verbs are not the chat's")
    // H8: where the window goes, in top-left points.
    let usable = CGRect(x: 0, y: 25, width: 1440, height: 875), window = CGRect(x: 100, y: 100, width: 600, height: 400)
    expect(MacWindow.frame(.left, window: window, usable: usable) == CGRect(x: 0, y: 25, width: 720, height: 875)
           && MacWindow.frame(.right, window: window, usable: usable) == CGRect(x: 720, y: 25, width: 720, height: 875)
           && MacWindow.frame(.maximize, window: window, usable: usable) == usable
           && MacWindow.frame(.bottom, window: window, usable: usable) == CGRect(x: 0, y: 463, width: 1440, height: 437)
           && MacWindow.frame(.center, window: window, usable: usable) == CGRect(x: 420, y: 263, width: 600, height: 400), "H8 halves, maximize, center")
    expect(MacWindow.frame(.rect, window: window, usable: usable, rect: CGRect(x: 1300, y: 0, width: 400, height: 2000))
           == CGRect(x: 1040, y: 25, width: 400, height: 875) && MacWindow.frame(.rect, window: window, usable: usable, rect: nil) == nil
           && MacWindow.frame(.rect, window: window, usable: usable, rect: CGRect(x: 0, y: 0, width: 0, height: 10)) == nil,
           "H8 a rect is kept on the display; no size, no move")
    expect(MacWindow.topLeft(CGRect(x: 0, y: 0, width: 1440, height: 875), primaryHeight: 900) == CGRect(x: 0, y: 25, width: 1440, height: 875)
           && MacWindow.topLeft(CGRect(x: 1440, y: 200, width: 1920, height: 1080), primaryHeight: 900) == CGRect(x: 1440, y: -380, width: 1920, height: 1080),
           "H8 Cocoa frames flip to top-left points")
    let displays = [(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visible: usable),
                    (frame: CGRect(x: 1440, y: -380, width: 1920, height: 1080), visible: CGRect(x: 1440, y: -380, width: 1920, height: 1055))]
    expect(MacWindow.usable(for: CGRect(x: 1300, y: 100, width: 600, height: 300), displays: displays) == displays[1].visible
           && MacWindow.usable(for: window, displays: displays) == usable && MacWindow.usable(for: CGRect(x: 9000, y: 9000, width: 5, height: 5), displays: displays) == nil,
           "H8 the display holding most of the window")
    expect(MacWindow.place(named: "left_half") == .left && MacWindow.place(named: "Maximize") == .maximize && MacWindow.place(named: "fill") == .maximize
           && MacWindow.place(named: "rect") == .rect && MacWindow.place(named: "sideways") == nil, "H8 place names")
    func events(_ role: String, web: Bool, pressable: Bool = true, reply: Bool = true) -> [String] {
        var events: [String] = []
        do {
            try MacControl.pressOnce(role: role, web: web, canPress: pressable,
                                     press: { events.append("AX"); return reply }, mouse: { events.append("mouse") })
        } catch let error as MacControl.HandError {
            expect(EyeRecovery.isFinal(error.message), "H1 lost press reply also stops cloud recovery")
            events.append("error")
        } catch { events.append("unexpected") }
        return events
    }
    expect(events("AXRow", web: true) == ["mouse"] && events("AXRow", web: false) == ["AX"], "H1 web row uses only the mouse")
    expect(events("AXButton", web: true, reply: false) == ["AX", "error"] && events("AXLink", web: true) == ["AX"],
           "H1 even a lost AX reply never retries via mouse")
    expect(events("AXButton", web: false, pressable: false) == ["mouse"], "H1 mouse once without press capability")
    expect(!first.checkWindows, "H4 off for chat")
    let rect = CGRect(x: 0, y: 0, width: 500, height: 500), point = CGPoint(x: 50, y: 50)
    let back = MacControl.WindowRef(pid: 1, id: 1, rect: rect)
    let front = MacControl.WindowRef(pid: 1, id: 2, rect: rect.offsetBy(dx: 30, dy: 0))
    let other = MacControl.WindowRef(pid: 2, id: 3, rect: rect)
    let twin = MacControl.WindowRef(pid: 1, id: 4, rect: rect)
    func clear(_ windows: [MacControl.WindowRef], _ id: CGWindowID? = nil) -> Bool {
        MacControl.uncovered(point, windows: windows, pid: 1, frame: rect, id: id)
    }
    expect(clear([back]) && !clear([]) && !clear([other, back]) && !clear([front, back]), "H4 reject missing or covered AX window")
    expect(!clear([back, twin]) && clear([back, twin], 1) && !clear([twin, back], 1), "H4 identical frames require exact front window ID")
    let lock = MacControl.InputLock()
    expect(lock.claim(first) == nil && lock.claim(first) == nil, "the first answer takes the lock and keeps it")
    expect(lock.claim(second) === first, "another answer is told who holds the screen")
    lock.release(second)
    expect(lock.holder === first, "only the holder releases the lock")
    lock.release(first)
    expect(lock.claim(second) == nil, "the lock is free once the answer ends")
    expect(MacControl.subject("Claude (개인)") == "Claude (개인)이" && MacControl.subject("ChatGPT (학교)") == "ChatGPT (학교)가",
           "the card says 이/가 after the name")

    // Keys.
    let shortcut = Hands.combo("cmd+shift+t")
    expect(shortcut?.key == 17 && shortcut?.flags == [.maskCommand, .maskShift], "cmd+shift+t is T with command and shift")
    expect(Hands.combo("Return")?.key == 36 && Hands.combo("f12")?.key == 111 && Hands.combo("hyper+x") == nil && Hands.combo("") == nil,
           "named keys, function keys and unknown modifiers")

    // Which tools each setting offers (Gemini too: agy gets the bridge as a plugin; Ollama never).
    func names(_ a: Account) -> Set<String> { Set(MacControl.tools(a).compactMap { $0["name"] as? String }) }
    for capability in [AICapability.screen, .input, .apps] { AICapabilities.set(.off, for: account, capability) }
    expect(!MacControl.enabled(account) && names(account).isEmpty, "everything off: no Mac tools")
    AICapabilities.set(.ask, for: account, .input)
    expect(MacControl.enabled(account) && names(account) == ["mac_click", "mac_drag", "mac_scroll", "mac_type", "mac_key", "mac_run"], "mouse and keyboard on ask")
    AICapabilities.set(.on, for: account, .apps)
    AICapabilities.set(.on, for: account, .screen)
    expect(names(account) == MacControl.handNames.union(["mac_screenshot", "mac_windows", "mac_ui", "mac_wait"]), "every Mac tool")
    AICapabilities.set(.ask, for: account, .screen)
    expect(!names(account).contains("mac_screenshot"), "screen viewing has no ask yet: ask offers no screenshot")
    let gemini = Account(id: "mac-hands-gemini-\(UUID())", provider: .gemini, name: "Gemini")
    AICapabilities.set(.on, for: gemini, .input)
    expect(MacControl.enabled(gemini) && names(gemini) == ["mac_click", "mac_drag", "mac_scroll", "mac_type", "mac_key", "mac_run"], "Gemini gets Mac tools like the others")
    let local = Account(id: "mac-hands-local-\(UUID())", provider: .ollama, name: "Gemma")
    AICapabilities.set(.on, for: local, .input)
    // Eye's full access (2026-12-26): no app is asked, Terminal and Settings included, but password apps; own windows and
    // password fields stay refused; the hands switched off refuse as before.
    func full(_ bundle: String, own: Bool = false, secure: Bool = false, rule: CapabilityRule = .on) -> MacControl.Verdict {
        MacControl.verdict(rule: rule, bundle: bundle, own: own, secure: secure, allowed: [], refused: [], reaskSensitive: true, full: true)
    }
    for bundle in ["com.apple.Terminal", "com.apple.systempreferences", "com.apple.Settings", "com.microsoft.VSCode", "com.apple.mail", "com.google.Chrome"] {
        expect(full(bundle) == .allow, "full access: \(bundle) without a card")
    }
    for bundle in ["com.apple.keychainaccess", "com.apple.Passwords", "com.1password.1password"] {
        expect(full(bundle) == .ask, "full access still asks for the password app \(bundle)")
    }
    expect(blocked(full("local.aiilluminati", own: true)) && blocked(full("com.apple.Safari", secure: true)) && blocked(full("com.apple.TextEdit", rule: .off)),
           "full access: own windows, password fields and hands off are still refused")
    expect(full("com.apple.Terminal", rule: .ask) == .ask, "ask on every action is not full access")
    expect(MacControl.fullAccessLine(risky: L("보내기 버튼", "Send button"), action: "Click", app: "Mail") == L("전권 허용 · 보내기 버튼 · Mail", "Allowed by full access · Send button · Mail"),
           "what a card would have asked is one line of the action log")
    expect(!first.fullAccess(), "the chat's mac_* tools never have full access")
    let handsBefore = AICapabilities.rule(EyeHands.account, .input), fullBefore = UserDefaults.app.object(forKey: EyeHands.fullAccessKey)
    defer {
        AICapabilities.set(handsBefore, for: EyeHands.account, .input)
        if let fullBefore { UserDefaults.app.set(fullBefore, forKey: EyeHands.fullAccessKey) } else { UserDefaults.app.removeObject(forKey: EyeHands.fullAccessKey) }
    }
    AICapabilities.set(.on, for: EyeHands.account, .input)
    UserDefaults.app.set(true, forKey: EyeHands.fullAccessKey)
    let fullScope = EyeHands.begin(room: nil, stop: {}, note: { _ in })
    let fullSession = MacControl.session(fullScope)
    expect(EyeHands.fullAccess && fullSession?.fullAccess() == true && fullSession?.riskyReturn == true,
           "an Eye goal with full access skips cards but still notices risky actions, to log them")
    AICapabilities.set(.ask, for: EyeHands.account, .input)
    expect(!EyeHands.fullAccess && fullSession?.fullAccess() == false, "read live: ask on every action ends full access from the next action")
    AICapabilities.set(.on, for: EyeHands.account, .input)
    expect(!MacControl.enabled(local) && names(local).isEmpty, "the local model gets no Mac tools")

    // A call outside a live answer, or after Esc, does nothing.
    func run(_ name: String, _ arguments: [String: Any], scope: UUID?) -> [String: Any] {
        var result: [String: Any]?
        Task { @MainActor in result = await MacControl.perform(name, arguments, scope: scope) }
        let until = Date().addingTimeInterval(10)
        while result == nil && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return result ?? [:]
    }
    func text(_ result: [String: Any]) -> String { ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }
    expect(run("mac_click", ["x": 1, "y": 1], scope: nil)["isError"] as? Bool == true, "no answer, no click")
    let scope = UUID()
    let session = MacControl.Session(account: account, room: UUID(), speaker: "Claude (개인)")
    MacControl.begin(scope, session)
    MacControl.end(scope)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    expect(session.stopped && run("mac_type", ["text": "hi"], scope: scope)["isError"] as? Bool == true, "an ended answer types nothing")
    // Stopped (Esc twice, "stop", the panel): the next action of a full-access goal does nothing either.
    MacControl.end(fullScope)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    expect(fullSession?.stopped == true && run("mac_click", ["x": 1, "y": 1], scope: fullScope)["isError"] as? Bool == true
           && run("mac_key", ["keys": "return"], scope: fullScope)["isError"] as? Bool == true, "a stopped full-access goal clicks and presses nothing")
    if !AXIsProcessTrusted() {
        let live = UUID()
        MacControl.begin(live, MacControl.Session(account: account, room: UUID(), speaker: "Claude (개인)"))
        let refused = run("mac_click", ["x": 1, "y": 1], scope: live)
        expect(refused["isError"] as? Bool == true && (text(refused).contains("손쉬운 사용") || text(refused).contains("Accessibility")),
               "without Accessibility the AI is told to turn it on")
        MacControl.end(live)
    }

    // "Ask": the chat's approval card with "Allow for this answer", in the 🔴 list; no answer in time = no, kept as timed out.
    _ = ToolHub.shared
    let wait = MacControl.approvalWait
    defer { MacControl.approvalWait = wait }
    MacControl.approvalWait = 1.5
    let room = UUID()
    func ask() -> () -> Bool? {
        var answer: Bool?
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            answer = MacControl.approve(MacControl.Approval(room: room, title: "Claude (개인)이 TextEdit에서 클릭하려고 해요", detail: "Click (1, 1)"))
            done.signal()
        }
        return {
            let until = Date().addingTimeInterval(10)
            while done.wait(timeout: .now()) == .timedOut && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return answer
        }
    }
    let allowed = ask()
    var card: ProjectApproval?
    let until = Date().addingTimeInterval(5)
    while card == nil && Date() < until {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        card = ProjectCenter.shared.requests.first { $0.room == room }
    }
    expect(card?.allowLabel == "이번 답에서 허용" || card?.allowLabel == "Allow for this answer", "the card offers Allow for this answer")
    expect(Blocked.count(requests: ProjectCenter.shared.requests, todos: TodoData()) >= 1, "the card counts in the inbox's 🔴")
    if let card { ProjectCenter.shared.decide(card.id, allow: true) }
    expect(allowed() == true, "Allow lets the action go on")
    let unanswered = ask()
    expect(unanswered() == false, "no answer in time counts as no")
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    expect(ProjectCenter.shared.expired.contains { $0.room == room }, "an unanswered card stays as timed out")
    ProjectCenter.shared.cancel(room: room)
    print("PASS: Mac hands (rules, coordinates, lock, keys, tools per setting, the ask card)")
}

// Review fixes: a card ends with its answer, typed text is never on the card or in the log.
func testMacHandsReview() {
    _ = ToolHub.shared
    let wait = MacControl.approvalWait
    defer { MacControl.approvalWait = wait }
    MacControl.approvalWait = 30
    let room = UUID()
    let account = Account(id: "mac-review-\(UUID())", provider: .claude, name: "Claude (개인)")
    let session = MacControl.Session(account: account, room: room, speaker: "Claude (개인)")
    var card = MacControl.Approval(room: room, title: "Claude (개인)이 Finder에서 클릭하려고 해요", detail: "Click (1, 1)")
    card.ended = { [session] in session.stopped }
    var answer: Bool?
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async { answer = MacControl.approve(card); done.signal() }
    var until = Date().addingTimeInterval(5)
    while !ProjectCenter.shared.requests.contains(where: { $0.room == room }) && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    expect(ProjectCenter.shared.requests.contains { $0.room == room }, "the card is shown")
    let stopped = Date()
    session.stopped = true
    until = Date().addingTimeInterval(5)
    while done.wait(timeout: .now()) == .timedOut && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    expect(answer == false && Date().timeIntervalSince(stopped) < 3, "a stopped answer's card is refused at once")
    expect(!ProjectCenter.shared.requests.contains { $0.room == room } && !ProjectCenter.shared.expired.contains { $0.room == room },
           "the stopped answer's card leaves the chat and the inbox (not kept as timed out)")
    print("PASS: Mac hands review (a card ends with its answer)")
}
