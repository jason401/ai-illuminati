import Foundation
import ApplicationServices
import AIAccounts
import AIProjects
@testable import AIChat
@testable import AIEye

// Mac hands (MacControl stage 4): the rules for one action, image pixels to screen points, the one-answer lock, which
// tools each setting offers, and the "ask" card going through the chat's approvals (so the chat, the 🔴 strip and the
// inbox show it) with no answer in time counted as no. Real clicks and typing need Accessibility: checked by hand.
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
