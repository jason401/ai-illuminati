import AppKit
import ApplicationServices

// The helper asks for Screen Recording and Accessibility, then writes what macOS answered (no screen content) to
// ~/Library/Logs/AI Illuminati/eye-helper-probe.json and quits after a minute. Run the probe twice (after a rebuild) to
// see whether a grant survives a new build signed with the same identity (question 2).
let screenBefore = CGPreflightScreenCaptureAccess()
let screenAsked = screenBefore ? true : CGRequestScreenCaptureAccess()
let axOptions = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
let ax = AXIsProcessTrustedWithOptions(axOptions)
let report: [String: Any] = ["bundle": Bundle.main.bundleIdentifier ?? "", "parent_pid": getppid(), "screen_before": screenBefore,
                             "screen_after_request": screenAsked, "accessibility": ax, "time": ISO8601DateFormatter().string(from: Date()),
                             "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""]
let logs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/AI Illuminati")
try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
    try? data.write(to: logs.appendingPathComponent("eye-helper-probe.json"))
    print(String(data: data, encoding: .utf8) ?? "")
}
DispatchQueue.main.asyncAfter(deadline: .now() + 60) { NSApp.terminate(nil) }
NSApplication.shared.run()
