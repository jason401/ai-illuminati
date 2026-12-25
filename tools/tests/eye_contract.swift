import Foundation
import AIAccounts
import AIEye

// The promises of the AIEye module, checked from outside it with only its public API (run_mode2.sh): Mac control is
// off without an account that allows it (no tools, a model on this Mac other than Illuminati gets none), the bridge
// waits longer only for hands and mac_wait, Esc stops only when pressed twice within a second, a spoken command splits
// into clauses (an app it knows opens by rule, the rest goes to the model), and the models window's Eye check reads its
// fixed screen from the app's resources. Nothing here looks at the screen or starts a model.
// contract needs: app resources
func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError("FAIL: " + message) }
}
let home = ProcessInfo.processInfo.environment["AI_ILLUMINATI_TEST_HOME"] ?? ""
expect(!home.isEmpty && AccountStore.home == home, "the Eye contract needs its own home")

// Mac control: nothing without an account; a model on this Mac (not Illuminati, not Eye's hands) never gets it.
expect(!MacControl.enabled(nil) && MacControl.tools(nil).isEmpty, "no account, no Mac tools")
let ollama = Account(id: "ollama-local", provider: .ollama, name: "Gemma", model: "gemma4:e4b")
expect(!MacControl.enabled(ollama) && MacControl.tools(ollama).isEmpty, "a local Ollama entry gets no Mac tools")
expect(MacControl.slowNames.isSuperset(of: ["mac_click", "mac_type", "mac_open", "mac_run", "mac_wait"])
       && !MacControl.slowNames.contains("mac_screenshot"), "hands and mac_wait are the slow names")
expect(MacControl.callWait("mac_screenshot") == 12 && MacControl.callWait("mac_wait") == 45
       && MacControl.callWait("mac_run") > MacControl.callWait("mac_click"), "each call has its wait")

// Esc twice within EyeEscGuard.window stops; once, or twice too far apart, does not.
var esc = EyeEscGuard()
let t0 = Date()
expect(!esc.press(at: t0) && esc.press(at: t0.addingTimeInterval(0.5)), "two Esc presses within a second stop")
expect(!esc.press(at: t0.addingTimeInterval(10)) && !esc.press(at: t0.addingTimeInterval(12)), "presses far apart do not")

// Spoken commands: an app it knows opens by rule; what is not an app goes to the model.
let isApp: (String) -> Bool = { $0 == "메일" }
expect(EyeIntents.parse("가장 최신 메일 열어", isApp: isApp).map(\.intent.code) == ["model"], "opening what is not an app is for the model")
expect(EyeIntents.parse("메일 열고 최신 메일 찾아서 답장 눌러", isApp: isApp).map(\.intent.code) == ["open:메일", "model"],
       "an app opens by rule and the rest goes to the model")

// The models window's Eye check: its fixed screen is in the app's resources (scoring: testModelSources).
guard let fixture = EyeCheck.fixture else { fatalError("FAIL: app resources have mlx_eye/check.json") }
expect(fixture.goals.count == 5 && fixture.goals.allSatisfy { g in fixture.boxes.contains { $0.label == g.target } }, "every goal names a drawn box")
print("PASS: AIEye contract")
