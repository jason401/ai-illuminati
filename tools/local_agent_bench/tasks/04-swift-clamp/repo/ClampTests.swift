import Foundation
func expect(_ ok: Bool, _ what: String) { if !ok { print("FAIL: \(what)"); exit(1) } }
expect(clamp(5, 0, 10) == 5, "inside")
expect(clamp(-1, 0, 10) == 0, "below")
expect(clamp(11, 0, 10) == 10, "above")
print("ok")
