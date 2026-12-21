import AppKit
import AIAccounts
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
    expect(EyeHands.supported("com.apple.Safari") && !EyeHands.supported("com.apple.finder") &&
           !EyeHands.supported("com.apple.mail") && !EyeHands.supported("com.apple.systempreferences") &&
           !EyeHands.supported(nil), "execution is restricted to known apps")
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
    expect(EyeHands.literal("계산기 열어") == .openApp("Calculator") && EyeHands.literal("Open TextEdit") == .openApp("TextEdit"),
           "launch commands name one supported application")
    expect(EyeHands.literal("open Terminal") == nil && EyeHands.literal("Open Safari then type Hello") == nil &&
           EyeHands.literal("open https://example.com") == nil, "unsupported or compound requests cannot take the launch shortcut")
    expect(EyeHands.literal("type Hello World") == .type("Hello World") && EyeHands.literal("한글이라고 입력해") == .type("한글"),
           "literal typing preserves case and spacing")
    let drag = EyeEngine.Answer.from(["action": ["do": "drag"], "point": [10, 11], "destination": [72, 73], "valid": true])
    expect(drag.point == CGPoint(x: 10, y: 11) && drag.destination == CGPoint(x: 72, y: 73), "drag endpoints are separate")
    expect(!EyeHands.supported("com.apple.Terminal") && EyeHands.applications.count == 5, "only the five named apps")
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

    // ⌃Space: macOS keeps it while "Select the previous input source" is on with that key.
    func hotKey(_ on: Bool, _ modifiers: Int) -> [String: Any] { ["60": ["enabled": NSNumber(value: on), "value": ["parameters": [32, 49, modifiers].map(NSNumber.init(value:))]]] }
    expect(EyeHands.systemTakesControlSpace(hotKey(true, 262144)), "the input source shortcut on ⌃Space takes it")
    expect(!EyeHands.systemTakesControlSpace(hotKey(false, 262144)), "turned off: ⌃Space is free")
    expect(!EyeHands.systemTakesControlSpace(hotKey(true, 786432)), "moved to ⌃⌥Space: free")
    expect(EyeHands.systemTakesControlSpace([:]) && !EyeHands.systemTakesControlSpace(nil), "never changed: on by default; not readable: no warning")
}
