import Foundation
import AIAccounts
import AIMacControl

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError("FAIL: " + message) }
}
let home = ProcessInfo.processInfo.environment["AI_ILLUMINATI_TEST_HOME"] ?? ""
expect(!home.isEmpty && AccountStore.home == home, "the Mac control contract needs its own home")
expect(!MacControl.enabled(nil) && MacControl.tools(nil).isEmpty, "no account, no Mac tools")
let ollama = Account(id: "ollama-local", provider: .ollama, name: "Gemma", model: "gemma4:e4b")
expect(!MacControl.enabled(ollama) && MacControl.tools(ollama).isEmpty, "a local Ollama entry gets no Mac tools")
expect(MacControl.slowNames.isSuperset(of: ["mac_click", "mac_type", "mac_open", "mac_run", "mac_wait"])
       && !MacControl.slowNames.contains("mac_screenshot"), "hands and mac_wait are the slow names")
expect(MacControl.callWait("mac_screenshot") == 12 && MacControl.callWait("mac_wait") == 45
       && MacControl.callWait("mac_run") > MacControl.callWait("mac_click"), "each call has its wait")
print("PASS: AIMacControl contract")
