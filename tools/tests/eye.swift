import Foundation
import AIAccounts
@testable import AIRuntime
@testable import AIIntegrations

// Eye of Providence: which screen tiles count as changed and how they become pictures for the model (merged, snapped to
// its token grid), the versions that tell whether the place an action points at is still what the model saw, the
// engine's answer and start command, its hold on the local model place, and the account MacControl checks for it.
// The stream itself, the model and real clicks need Screen Recording, MLX and Accessibility: tools/eye_bench.py and by hand.
func testEye() {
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

    // The engine's answer, as the server writes it.
    let answer = EyeEngine.Answer.from(["action": ["do": "click", "x": 854, "y": 291], "point": [1291.2, 285.8], "text": "{…}", "valid": true,
                                        "total_ms": 253, "need_keyframe": false])
    expect(answer.action == "click" && answer.x == 854 && answer.point == CGPoint(x: 1291.2, y: 285.8) && answer.valid, "a click answer")
    let bad = EyeEngine.Answer.from(["action": ["do": "wait"], "valid": false])
    expect(bad.action == "wait" && !bad.valid && bad.point == nil, "an answer that did not fit is a wait")
    expect(EyeEngine.command(repo: "a/b'c").hasSuffix("serve --engine eye --model 'a/bc' --port \(EyeEngine.port)"), "the start command quotes the repo")
    expect(EyeEngine.rekeyShare("mlx-community/Qwen3.5-2B-4bit") < 0.01 && EyeEngine.rekeyShare("mlx-community/Qwen3.5-4B-4bit") > 0.3,
           "a model that cannot point inside changes gets keyframes after small changes")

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
}
