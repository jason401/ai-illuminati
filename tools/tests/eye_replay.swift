import Foundation
import AIAccounts
@testable import AIEye

// Same prompt, fake subscription CLI and answer mapping as the live path. Never dispatch a hand.
func testEyeReplay(display: CGRect, marks: EyeMarkSnapshot, scenario: ([String?]) -> Void,
                   decide: (String, String) -> Result<[EyeAnswer], EyeFailure>) {
    let cases: [(String, String, EyeHands.Action?)] = [
        ("To 눌러", #"{"action":"click","mark":7}"#, .mark(7, label: "To", right: false, double: false)),
        ("Focus address", #"{"action":"key","keys":"cmd+l"}"#, .key("cmd+l")),
        ("Missing control", #"{"action":"click","mark":97}"#, nil),
        ("No executable answer", #"{"action":"unknown"}"#, nil)
    ]
    scenario(cases.map { $0.1 })
    let start = Date()
    var right = 0
    for (goal, _, expected) in cases {
        guard case .success(let answers) = decide(goal, EyeMarks.promptLines(marks)),
              let first = answers.first else { continue }
        let got = first.valid ? EyeAnswerMap.action(first, screen: display, marks: marks) : nil
        if got == expected { right += 1 }
    }
    print("  eye replay (synthetic, fake CLI): \(right)/\(cases.count) first actions, \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    expect(right == cases.count, "replay: first action or safe rejection")
}

func testEyeTrace() {
    let dir = URL(fileURLWithPath: AccountStore.home).appendingPathComponent(UUID().uuidString)
    let fm = FileManager.default
    defer { try? fm.removeItem(at: dir) }
    expect(!EyeTrace.allowed(enabled: false, bundle: "com.apple.Safari", secure: false)
           && !EyeTrace.allowed(enabled: true, bundle: "com.apple.Passwords", secure: false)
           && !EyeTrace.allowed(enabled: true, bundle: "com.apple.Safari", secure: true)
           && !EyeTrace.allowed(enabled: true, bundle: nil, secure: false)
           && EyeTrace.allowed(enabled: true, bundle: "com.apple.Safari", secure: false), "trace consent and sensitive apps")
    let row = EyeTrace(id: UUID(), route: "rule", action: "click", result: "confirmed", display: .zero, marks: [], elapsedMS: 4)
    do {
        try row.save(in: dir)
        let file = dir.appendingPathComponent(row.id.uuidString + ".json")
        let data = try Data(contentsOf: file)
        let decoded = try JSONDecoder().decode(EyeTrace.self, from: data)
        let attrs = try fm.attributesOfItem(atPath: file.path)
        expect(decoded.id == row.id && attrs[.posixPermissions] as? Int == 0o600, "private trace only")
        EyeTrace.prune(in: dir, now: Date().addingTimeInterval(6 * 86400))
        expect(fm.fileExists(atPath: file.path), "six day trace kept")
        EyeTrace.prune(in: dir, now: Date().addingTimeInterval(8 * 86400))
        expect(!fm.fileExists(atPath: file.path), "expired trace removed")
    } catch { expect(false, "trace round trip: \(error)") }
    let clock = EyeCallTiming(row.id)
    for event in ["launch", "first", "first", "result", "exit"] { clock.event(event) }
    let times = clock.value
    expect(times.stepID == row.id && [times.launchMS, times.firstTokenMS, times.resultMS, times.exitMS].compactMap { $0 }.count == 4,
           "CLI stages on one step")
}
