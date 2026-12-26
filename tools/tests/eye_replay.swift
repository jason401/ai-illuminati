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
    let snapshot = EyeMarkSnapshot(appBundle: "com.apple.Safari", appPID: 1, display: CGRect(x: 0, y: 0, width: 800, height: 600),
                                   marks: [EyeMark(number: 7, role: "AXTextField", label: "To", value: "secret@example.com",
                                                   box: CGRect(x: 1, y: 2, width: 3, height: 4), source: .ax, dateRank: nil)])
    let row = EyeTrace(id: UUID(), goal: "To에 입력해", route: "cloud", action: "click", result: "confirmed", why: "agent step", mark: 7,
                       display: .zero, marks: EyeTrace.marks(snapshot), note: "Numbered controls…", answer: #"{"action":"click","mark":7}"#, elapsedMS: 4)
    do {
        try row.save(in: dir, png: Data([0x89, 0x50, 0x4E, 0x47]))
        let file = dir.appendingPathComponent(row.id.uuidString + ".json"), picture = dir.appendingPathComponent(row.id.uuidString + ".png")
        let data = try Data(contentsOf: file)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(EyeTrace.self, from: data)
        let attrs = try fm.attributesOfItem(atPath: file.path), pictureAttrs = try fm.attributesOfItem(atPath: picture.path)
        expect(decoded.id == row.id && decoded.mark == 7 && decoded.marks.first?.label == "To" && decoded.answer == row.answer
               && attrs[.posixPermissions] as? Int == 0o600 && pictureAttrs[.posixPermissions] as? Int == 0o600, "private trace only")
        expect(!(String(data: data, encoding: .utf8) ?? "").contains("secret@example.com"), "a field's value is never kept")
        let unnamed = EyeMarkSnapshot(appBundle: "com.apple.Safari", appPID: 1, display: .zero,
                                      marks: [EyeMark(number: 1, role: "textfield", label: "my-pin-1234", value: "my-pin-1234",
                                                      box: .zero, source: .ax, dateRank: nil)])
        expect(EyeTrace.marks(unnamed).first?.label == "", "a value standing in for a missing name is not kept either")
        EyeTrace.prune(in: dir, now: Date().addingTimeInterval(6 * 86400))
        expect(fm.fileExists(atPath: file.path) && fm.fileExists(atPath: picture.path), "six day trace kept")
        EyeTrace.prune(in: dir, now: Date().addingTimeInterval(8 * 86400))
        expect(!fm.fileExists(atPath: file.path) && !fm.fileExists(atPath: picture.path), "expired trace and its screen removed")
    } catch { expect(false, "trace round trip: \(error)") }
    expect(!UserDefaults.app.bool(forKey: EyeTrace.enabledKey), "the trace is off unless the user turns it on")
    // M4: the cloud prompt reaches the step's record only while the trace is on, once.
    let step = UUID()
    EyeTrace.sent(step, prompt: "You operate this Mac…")
    expect(EyeTrace.takePrompt(step) == nil, "no prompt kept while the trace is off")
    UserDefaults.app.set(true, forKey: EyeTrace.enabledKey)
    EyeTrace.sent(step, prompt: "You operate this Mac…")
    UserDefaults.app.removeObject(forKey: EyeTrace.enabledKey)
    expect(EyeTrace.takePrompt(step) == "You operate this Mac…" && EyeTrace.takePrompt(step) == nil, "the prompt goes to its step once")
    let clock = EyeCallTiming(row.id)
    for event in ["launch", "first", "first", "result", "exit"] { clock.event(event) }
    let times = clock.value
    expect(times.stepID == row.id && [times.launchMS, times.firstTokenMS, times.resultMS, times.exitMS].compactMap { $0 }.count == 4,
           "CLI stages on one step")
    // M2: the eye.jsonl row carries every part of a step: settle, capture, marks, the call's stages, execution, and for a
    // spoken goal its last words → first action.
    var timing = EyeTiming(kind: "direct", visionMS: 0, prefillMS: 0, decodeMS: 0, tokens: 0, decisionMS: 3)
    timing.speechMS = 410; timing.heardMS = 380; timing.ttfaMS = 30; timing.executionMS = 12
    let keys = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(timing)) as? [String: Any]).map { Set($0.keys) } ?? []
    expect(keys.isSuperset(of: ["settleMS", "captureMS", "marksMS", "decisionMS", "executionMS", "approvalMS", "ttfaMS",
                                "speechMS", "heardMS", "route", "routeWhy"]), "a step's timing row: \(keys.sorted())")
}
