import AppKit
import AIAccounts
import AILocalization
@testable import AIChat
@testable import AIRuntime
@testable import AIIntegrations

// Eye of Providence: which screen tiles count as changed and how they become pictures for the model (merged, snapped to
// its token grid), the versions that tell whether the place an action points at is still what the model saw, the
// engine's answer and start command, its hold on the local model place, the account MacControl checks for it, and voice:
// stop words, when a said sentence is finished, its own events against the user's mouse, and who holds ⌃Space.
// The stream itself, the model, the microphone and real clicks need Screen Recording, MLX, a microphone and Accessibility:
// tools/eye_bench.py and by hand.
func testEye() {
    expect(EyeController.actionLimit(-1) == 15 && EyeController.actionLimit(3) == 3 && EyeController.actionLimit(100) == 15, "action limit is bounded")
    var motion = EyeMotion()
    motion.note([7], at: 0)
    motion.note([7], at: 0.5)
    motion.note([7], at: 1)
    expect(motion.moving(7, at: 1.5) && !motion.moving(8, at: 1.5) && !motion.moving(7, at: 2.3), "animation settles without masking other tiles")
    expect(EyeHands.allowedApp("com.apple.Safari") && EyeHands.allowedApp("com.apple.finder") &&
           EyeHands.allowedApp("com.apple.mail") && EyeHands.allowedApp("com.apple.systempreferences") &&
           !EyeHands.allowedApp(nil) && !EyeHands.allowedApp(""), "W3: any installed app except empty/own is allowed")
    let chat = Discussion(model: AppModel())
    let first = UUID(), second = UUID()
    let room = chat.recordEye(first, goal: "observe", line: "proposed")
    expect(room == chat.recordEye(second, goal: "execute", line: "approved"), "one history for Eye")
    _ = chat.recordEye(first, goal: nil, line: "late")
    let turns = chat.conversation(room).turns.suffix(2)
    expect(turns.first?.final == "proposed\n\nlate" && turns.last?.final == "approved", "late events stay with their own goal")
    expect(RemoteChats.send(chat, room: room, text: "no", photos: []) != nil, "Eye history is read only remotely")
    let timing = EyeEngine.Answer.from(["decode_ms": 14, "prefill_ms": 9])
    expect(timing.decodeMS == 14 && timing.prefillMS == 9, "decision timings are separate")
    let row = EyeTiming(kind: "delta", visionMS: 3, prefillMS: 7, decodeMS: 5, tokens: 100, decisionMS: 17)
    let data = (try? JSONEncoder().encode(row)) ?? Data()
    let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    expect(Set(fields?.keys.map { $0 } ?? []) == Set(["kind","visionMS","prefillMS","decodeMS","tokens","decisionMS","approvalMS","executed"]), "timing has no content")

    // Tiles: 16-point squares; a rectangle covers the tiles it touches, cut to the screen.
    var tiles = EyeTiles(width: 100, height: 40)
    expect(tiles.columns == 7 && tiles.rows == 3 && tiles.count == 21, "tiles cover the screen, the last ones cut")
    expect(tiles.indices(in: CGRect(x: 15, y: 0, width: 2, height: 2)) == [0, 1], "a rectangle on a tile edge touches both tiles")
    expect(tiles.indices(in: CGRect(x: 90, y: 30, width: 50, height: 50)) == [12, 13, 19, 20], "a rectangle past the screen is cut to it")
    expect(tiles.rect(6) == CGRect(x: 96, y: 0, width: 4, height: 16), "the last column is cut to the screen")

    // Versions: what the model saw against now.
    let seen = tiles.versions
    let marked = tiles.mark([1, 2, 8])
    expect(marked == [CGRect(x: 16, y: 0, width: 32, height: 32)], "touching changed tiles merge into one rectangle")
    expect(tiles.share(since: seen) == 3.0 / 21.0, "the changed share counts tiles")
    expect(tiles.changed(near: CGPoint(x: 20, y: 5), since: seen, radius: 2), "a point in a changed tile has changed since the model looked")
    expect(!tiles.changed(near: CGPoint(x: 90, y: 35), since: seen, radius: 2), "a point far from the change has not")
    expect(tiles.changed(near: CGPoint(x: 90, y: 35), since: [], radius: 2), "no versions kept (no keyframe yet): everything counts as changed")
    let now = tiles.versions
    _ = tiles.mark([20])
    expect(tiles.rects(since: now, unit: 0) == [CGRect(x: 96, y: 32, width: 4, height: 8)], "only what changed since the last picture is sent")

    // Merging and snapping to the model's grid.
    expect(EyeTiles.merge([CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 30, y: 0, width: 10, height: 10)], gap: 24).count == 1,
           "rectangles 20 points apart join with a gap of 24")
    expect(EyeTiles.merge([CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 30, y: 0, width: 10, height: 10)], gap: 0).count == 2,
           "rectangles apart stay apart")
    expect(EyeTiles.snap(CGRect(x: 40, y: 10, width: 30, height: 20), unit: 32, in: CGRect(x: 0, y: 0, width: 1000, height: 1000))
           == CGRect(x: 32, y: 0, width: 64, height: 32), "a change grows out to whole model tokens")
    expect(EyeTiles.snap(CGRect(x: 990, y: 10, width: 9, height: 9), unit: 32, in: CGRect(x: 0, y: 0, width: 1000, height: 1000)).maxX == 1000,
           "snapping stays on the screen")

    expect(EyeTiles.context(CGRect(x: 1008, y: 0, width: 404, height: 353), in: CGSize(width: 1512, height: 982))
           == CGRect(x: 816, y: 0, width: 696, height: 545), "a context crop stays inside the display")
    expect(EyeTiles.context(CGRect(x: 100.5, y: 100.5, width: 16, height: 16), in: CGSize(width: 1000, height: 982))
           == CGRect(x: 68, y: 68, width: 81, height: 81), "a small change has bounded padding and integral edges")

    // The engine's answer, as the server writes it.
    let answer = EyeEngine.Answer.from(["action": ["do": "click", "x": 854, "y": 291], "point": [1291.2, 285.8], "text": "{…}", "valid": true,
                                        "total_ms": 253, "need_keyframe": false])
    expect(answer.action == "click" && answer.x == 854 && answer.point == CGPoint(x: 1291.2, y: 285.8) && answer.valid, "a click answer")
    // The rules' actions for one request (no screen needed): EyeIntents reads it, EyeHands.plain acts.
    func literal(_ said: String) -> EyeHands.Action? {
        let clauses = EyeIntents.parse(said, isApp: { EyeApps.shared.knows($0) })
        guard clauses.count == 1, case .act(let action)? = EyeHands.plain(clauses[0].intent) else { return nil }
        return action
    }
    expect(literal("계산기 열어") == .openApp("com.apple.calculator") && literal("Open TextEdit") == .openApp("com.apple.TextEdit"),
           "launch commands resolve to bundle IDs")
    expect(literal("open Terminal") == .openApp("com.apple.Terminal") && literal("메일 열어") == .openApp("com.apple.mail")
           && literal("Open Safari then type Hello") == nil, "all installed apps launch; compound requests split")
    expect(literal("open https://example.com") == .openURL("https://example.com") && literal("애플 닷컴 들어가") == .openURL("https://apple.com"),
           "an address opens as a web page")
    expect(literal("날씨 검색해") == .openURL("https://www.google.com/search?q=%EB%82%A0%EC%94%A8")
           && literal("search a&b") == .openURL("https://www.google.com/search?q=a%26b"), "a search is a search page, its words escaped")
    expect(literal("type Hello World") == .type("Hello World") && literal("한글이라고 입력해") == .type("한글"),
           "literal typing preserves case and spacing")
    expect(EyeHands.plain(.quit("Safari")).map { if case .refuse = $0 { return true }; return false } == true
           && EyeHands.plain(.model("가장 최신 메일 열어")) == .look && EyeHands.plain(.newTab) == nil, "a refusal says why; the model looks")
    let drag = EyeEngine.Answer.from(["action": ["do": "drag"], "point": [10, 11], "destination": [72, 73], "valid": true])
    expect(drag.point == CGPoint(x: 10, y: 11) && drag.destination == CGPoint(x: 72, y: 73), "drag endpoints are separate")
    // W3: EyeApps pure matching (exact, alias, Jamo typo, ambiguous prefix) and live Mac scan.
    let fakeApps = [
        EyeAppInfo(bundleID: "com.apple.Preview", name: "미리보기", names: ["Preview", "미리보기", "프리뷰"]),
        EyeAppInfo(bundleID: "com.apple.reminders", name: "미리 알림", names: ["Reminders", "미리 알림", "리마인더"]),
        EyeAppInfo(bundleID: "com.apple.Safari", name: "Safari", names: ["Safari", "사파리"]),
        EyeAppInfo(bundleID: "com.google.Chrome", name: "Google Chrome", names: ["Google Chrome", "Chrome", "크롬"]),
        EyeAppInfo(bundleID: "com.kakao.KakaoTalkMac", name: "KakaoTalk", names: ["KakaoTalk", "카카오톡", "카톡"]),
    ]
    expect(EyeApps.match("사파리", in: fakeApps) == .one(fakeApps[2]) && EyeApps.match("카톡", in: fakeApps) == .one(fakeApps[4])
           && EyeApps.match("구글 크롬", in: fakeApps) == .one(fakeApps[3]), "exact and alias matches")
    expect(EyeApps.match("사파라", in: fakeApps) == .one(fakeApps[2]), "small Jamo edit distance finds the unique app")
    if case .ambiguous(let list) = EyeApps.match("미리", in: fakeApps) {
        expect(list.count == 2 && EyeApps.askChoices(list).contains("①") && EyeApps.askChoices(list).contains("②"), "ambiguous stem asks")
    } else { expect(false, "미리 must be ambiguous between Preview and Reminders") }
    expect(EyeApps.match("없는앱이름xyz", in: fakeApps) == .none, "unknown app returns none")
    let installed = EyeApps.shared.all
    expect(installed.count >= 10, "live Mac scan finds installed GUI apps (\(installed.count))")
    for (said, bundle) in [("사파리", "com.apple.Safari"), ("Safari", "com.apple.Safari"), ("파인더", "com.apple.finder"),
                           ("계산기", "com.apple.calculator"), ("메모", "com.apple.Notes"), ("메일", "com.apple.mail"),
                           ("터미널", "com.apple.Terminal"), ("미리보기", "com.apple.Preview"), ("텍스트 편집", "com.apple.TextEdit")] {
        if case .one(let info) = EyeApps.shared.match(said) {
            expect(info.bundleID == bundle, "live match \(said) → \(bundle), got \(info.bundleID)")
        } else {
            expect(false, "live match failed for \(said)")
        }
    }
    expect(EyeHands.clickLabel("Click the Refresh button") == "refresh" && EyeHands.clickLabel("검색 버튼 눌러") == "검색",
           "click commands extract literal labels")
    expect(EyeEngine.rekeyShare(EyeEngine.models[2]) == 0.004, "0.8B is not 8B")
    let bad = EyeEngine.Answer.from(["action": ["do": "wait"], "valid": false])
    expect(bad.action == "wait" && !bad.valid && bad.point == nil, "an answer that did not fit is a wait")
    expect(EyeEngine.command(repo: "a/b'c").hasSuffix("serve --engine eye --model 'a/bc' --port \(EyeEngine.port)"), "the start command quotes the repo")
    expect(EyeEngine.rekeyShare("mlx-community/Qwen3.5-2B-4bit") == 0.35 && EyeEngine.rekeyShare("mlx-community/Qwen3.5-4B-4bit") > 0.3,
           "2B and 4B use guarded incremental views")

    // While Eye is on it holds the local model place: other local models are refused with the words a TODO waits on.
    EyeEngine.mark(true)
    let refusal = LocalServer.pairBlock(for: nil)
    expect(refusal.map(LocalServer.isPairBlock) == true, "another local model is refused while Eye is on")
    expect(LocalServer.pairBlock(for: EyeEngine.account(EyeEngine.models[0])) == nil, "Eye's own server is not refused")
    EyeEngine.mark(false)
    expect(LocalServer.pairBlock(for: nil) == nil, "off: nothing in the way")

    // The account MacControl checks: Mac control only once its input rule is not off; keys from a short list.
    let account = EyeHands.account
    AICapabilities.set(.off, for: account, .input)
    expect(!MacControl.enabled(account), "Eye with mouse and keyboard off has no Mac control")
    AICapabilities.set(.ask, for: account, .input)
    expect(MacControl.enabled(account), "Eye with mouse and keyboard on ask may act")
    expect(MacControl.tools(account).compactMap { $0["name"] as? String }.contains("mac_click"), "its clicks go through mac_click's checks")
    AICapabilities.set(.off, for: account, .input)
    expect(EyeHands.allowedKey("cmd+L") && EyeHands.allowedKey("return") && !EyeHands.allowedKey("cmd+q") && !EyeHands.allowedKey("cmd+option+esc"),
           "keys come from a short list")

    // Voice: a stop word said alone stops at once; with more words it is a goal ("음악 멈춰" pauses music).
    expect(EyeSpeech.heard("멈춰.") == .stop && EyeSpeech.heard("그만 해") == .stop && EyeSpeech.heard("Stop!") == .stop && EyeSpeech.heard("stop it") == .stop,
           "stop words, with spaces, case and punctuation")
    expect(EyeSpeech.heard("음악 멈춰") == .goal("음악 멈춰") && EyeSpeech.heard("Safari 열어서 유튜브 검색해.") == .goal("Safari 열어서 유튜브 검색해"),
           "a longer sentence is a goal, its end mark dropped")
    expect(EyeSpeech.heard("음") == .nothing && EyeSpeech.heard(" . ") == .nothing, "a sound or nothing is no goal")

    // A sentence: shown while heard, given only after a pause with nothing new; pieces join.
    let t0 = Date(timeIntervalSince1970: 1000)
    var phrase = EyeSpeech.Phrase()
    expect(phrase.heard("사파리", final: false, at: t0) == nil && phrase.shown == "사파리", "what is being heard is shown")
    expect(phrase.take(now: t0.addingTimeInterval(5)) == nil, "a half sentence never becomes a goal")
    _ = phrase.heard("사파리 열고", final: true, at: t0.addingTimeInterval(1))
    expect(phrase.take(now: t0.addingTimeInterval(1.5)) == nil, "not yet: the speaker may go on")
    _ = phrase.heard("유튜브", final: false, at: t0.addingTimeInterval(1.6))
    expect(phrase.shown == "사파리 열고 유튜브" && phrase.take(now: t0.addingTimeInterval(9)) == nil, "still speaking: nothing given")
    _ = phrase.heard("유튜브 검색해", final: true, at: t0.addingTimeInterval(2))
    expect(phrase.take(now: t0.addingTimeInterval(2.05 + EyeSpeech.Phrase.pause)) == .goal("사파리 열고 유튜브 검색해"), "after the pause: one sentence")
    expect(phrase.take(now: t0.addingTimeInterval(20)) == nil && phrase.shown.isEmpty, "given once")
    expect(phrase.heard("그만", final: true, at: t0.addingTimeInterval(21)) == .stop && phrase.take(now: t0.addingTimeInterval(30)) == nil,
           "a stop word alone stops at once, not after the pause")
    _ = phrase.heard("메일 열고", final: true, at: t0.addingTimeInterval(31))
    expect(phrase.heard("그만", final: true, at: t0.addingTimeInterval(31.2)) == nil
           && phrase.take(now: t0.addingTimeInterval(33)) == .goal("메일 열고 그만"), "inside a sentence it is part of the goal")

    // The user's mouse pauses a goal; MacControl's own events (its marker) do not.
    let own = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: .zero, mouseButton: .left)!
    own.setIntegerValueField(.eventSourceUserData, value: 0x4149_4C4C)
    let user = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: .zero, mouseButton: .left)!
    expect(NSEvent(cgEvent: own).map(EyeHands.isOwn) == true && NSEvent(cgEvent: user).map(EyeHands.isOwn) == false, "Eye's own mouse is told from the user's")

    // Short replies answer Eye's question; a transcriber stalled mid-sentence says so instead of staying silent.
    expect(EyeSpeech.heard("응") == .reply("응") && EyeSpeech.heard("네.") == .reply("네") && EyeSpeech.heard("OK") == .reply("OK")
           && EyeSpeech.heard("아니") == .reply("아니"), "short replies are kept, not dropped as a sound")
    var stalled = EyeSpeech.Phrase()
    _ = stalled.heard("사파리 열", final: false, at: t0)
    expect(stalled.stalled(now: t0.addingTimeInterval(4)) == nil, "still within the stall time")
    expect(stalled.stalled(now: t0.addingTimeInterval(EyeSpeech.Phrase.stall)) == .unclear("사파리 열") && stalled.shown.isEmpty
           && stalled.stalled(now: t0.addingTimeInterval(20)) == nil, "a stalled sentence is reported once")

    // Opening an app, said in many ways (W1/W3: open variants across all installed apps).
    for said in ["사파리 열어", "사파리 좀 열어줘", "사파리를 열어봐", "Safari 열어주세요", "계산기 켜줘", "계산기 실행해",
                 "텍스트 편집 열어", "텍스트 편집기 실행시켜", "미리 보기 열어", "메일 열어", "메모 열어줘", "파인더 띄워",
                 "open safari", "launch calculator"] {
        expect(literal(said).map { if case .openApp = $0 { return true }; return false } == true, "opens an app: " + said)
    }
    expect(literal("사파리 열어") == .openApp("com.apple.Safari") && literal("텍스트 편집 열어") == .openApp("com.apple.TextEdit"), "the right app")
    for said in ["사파리 열지 마", "사파리 열고 애플 검색해", "사파리에서 열어", "없는앱12345 열어"] {
        expect(literal(said) == nil, "not a plain launch: " + said)
    }

    // Turns: one result each, never a second; progress after the end is ignored; ledger never ended are listed.
    var ledger = EyeTurns()
    let a = ledger.begin("사파리 열어", voice: true, at: t0)
    expect(ledger.open.map(\.id) == [a] && !ledger.silent(now: t0.addingTimeInterval(1)) && ledger.silent(now: t0.addingTimeInterval(EyeTurns.quiet)),
           "an open turn; silent after the quiet time")
    ledger.add(a, EyeStep("Safari 열기", .doing), at: t0.addingTimeInterval(0.5))
    ledger.progress(a, .card("Safari 열기"))
    expect(ledger.turn(a)?.outcome == .card("Safari 열기") && ledger.turn(a)?.steps == "① Safari 열기 …", "a card is not an end")
    expect(ledger.finish(a, .done("Safari")) && !ledger.finish(a, .failed("late")), "the first result counts, a late one is refused")
    ledger.progress(a, .working("again"))
    expect(ledger.turn(a)?.outcome == .done("Safari") && ledger.turn(a)?.steps == "① Safari 열기 ✓" && ledger.open.isEmpty, "an ended turn stays ended")
    expect(!ledger.finish(a, .working("x")) && !ledger.finish(UUID(), .done("")), "progress is no result; an unknown turn has none")
    let b = ledger.begin("메일 열고", voice: true, at: t0)
    ledger.add(b, EyeStep("Mail 열기", .doing))
    ledger.finish(b, .stopped("사용자가 멈춤"))
    expect(ledger.turn(b)?.understood.first?.state == .cancelled, "a stopped turn's running step is cancelled")
    for _ in 0..<60 { let id = ledger.begin("x", voice: false); ledger.finish(id, .answered("y")) }
    expect(ledger.all.count == EyeTurns.kept, "ledger kept are bounded")
    expect(EyeOutcome.failed("이유").line.contains("이유") && EyeOutcome.done("").terminal && !EyeOutcome.working("").terminal, "result lines")

    // The panel's three lines draw what the turn says.
    var shown = EyeTurns()
    let c = shown.begin("계산기 켜줘", voice: true)
    var lines = EyePanel.lines(shown.turn(c), hearing: "", silent: false)
    expect(lines.heard == "🎙 계산기 켜줘" && lines.understood.hasPrefix("→") && lines.result == EyeOutcome.working("").line, "a new turn shows at once")
    lines = EyePanel.lines(shown.turn(c), hearing: "", silent: true)
    expect(lines.result.hasSuffix(L("생각하는 중", "still thinking")), "a quiet turn says it is still thinking")
    shown.add(c, EyeStep("Calculator 열기", .doing))
    shown.finish(c, .done("열림"))
    lines = EyePanel.lines(shown.turn(c), hearing: "메일", silent: false)
    expect(lines.heard == "🎙 메일" && lines.understood == "① Calculator 열기 ✓" && lines.result == EyeOutcome.done("열림").line,
           "a finished turn keeps its lines; what is being heard shows on top")

    // Every request gets a result, also when Eye is off (it is off in tests): no silent path.
    MainActor.assumeIsolated {
        let eye = EyeController.shared
        eye.record = { _, _, _ in UUID() }
        let off = eye.submit("사파리 열어", voice: true)
        expect(off.flatMap { eye.turns.turn($0) }.map { if case .failed(let why) = $0.outcome { return why.contains(L("꺼져", "off")) }; return false } == true,
               "off: the turn says Eye is off")
        let nothing = eye.submit("멈춰", voice: true)
        expect(nothing.flatMap { eye.turns.turn($0)?.outcome } == .answered(L("멈출 일이 없어.", "Nothing to stop.")), "stop with nothing running answers")
        let yes = eye.submit("응", voice: true)
        expect(yes.flatMap { eye.turns.turn($0) }.map { if case .failed = $0.outcome { return true }; return false } == true, "a reply to no question is answered")
        expect(eye.submit("음", voice: true) == nil && eye.submit("  ", voice: false) == nil, "a sound or an empty Enter is no request")
        let typed = eye.submit("a", voice: false)
        expect(typed.flatMap { eye.turns.turn($0) }.map { if case .failed = $0.outcome { return true }; return false } == true, "one typed letter is answered")
        let unclear = eye.submit("사파리 열", voice: true, as: .unclear("사파리 열"))
        expect(unclear.flatMap { eye.turns.turn($0) }.map { if case .failed = $0.outcome { return true }; return false } == true, "an unclear sentence is answered")
        expect(eye.turns.open.isEmpty, "no request is left without a result")
        eye.record = nil
    }

    // Main-thread lag percentiles.
    var lag = EyeLag()
    expect(lag.percentile(0.95) == 0, "no samples")
    for ms in 1...100 { lag.add(Double(ms)) }
    expect(lag.percentile(0.5) == 50 && lag.percentile(0.95) == 95 && lag.max == 100 && lag.count == 100, "p50 and p95")
    for _ in 0..<2000 { lag.add(1) }
    expect(lag.count == EyeLag.kept, "lag samples are bounded")
    let lagRow = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(EyeLagRow(p50MS: 1, p95MS: 2, maxMS: 3, samples: 4, chatP95MS: 5, chatMaxMS: 6, chatSamples: 7)))) as? [String: Any]
    expect(lagRow?["kind"] as? String == "main_lag" && lagRow?.count == 8, "the lag row has numbers only")

    // ⌃Space: macOS keeps it while "Select the previous input source" is on with that key.
    func hotKey(_ on: Bool, _ modifiers: Int) -> [String: Any] { ["60": ["enabled": NSNumber(value: on), "value": ["parameters": [32, 49, modifiers].map(NSNumber.init(value:))]]] }
    expect(EyeHands.systemTakesControlSpace(hotKey(true, 262144)), "the input source shortcut on ⌃Space takes it")
    expect(!EyeHands.systemTakesControlSpace(hotKey(false, 262144)), "turned off: ⌃Space is free")
    expect(!EyeHands.systemTakesControlSpace(hotKey(true, 786432)), "moved to ⌃⌥Space: free")
    expect(EyeHands.systemTakesControlSpace([:]) && !EyeHands.systemTakesControlSpace(nil), "never changed: on by default; not readable: no warning")
}
