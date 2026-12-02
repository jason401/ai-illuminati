import Foundation
func expect(_ ok: Bool, _ what: String) { if !ok { print("FAIL: \(what)"); exit(1) } }
func hangul(_ text: String) -> Bool { text.unicodeScalars.contains { $0.value >= 0xAC00 && $0.value <= 0xD7A3 } }
korean = false
expect(stoppedBanner("Qwen") == "Qwen stopped answering.", "english banner kept")
expect(retryButtonTitle == "Try again", "english button kept")
korean = true
let ko = stoppedBanner("Qwen")
expect(ko.contains("Qwen") && hangul(ko), "korean banner has the name and Hangul")
expect(hangul(retryButtonTitle), "korean button (it must follow the language each time it is read)")
korean = false
expect(retryButtonTitle == "Try again", "button switches back to english")
print("ok")
