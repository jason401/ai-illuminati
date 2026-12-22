import AppKit

// Plan step H, question 1: a helper app inside the bundle (Contents/Helpers/Probe Helper.app), started by the parent with
// NSWorkspace as the real app would start Eye.app. Does macOS then ask for and list Screen Recording and Accessibility
// under the helper's own name, not the parent's? The parent asks for nothing itself.
let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Probe Helper.app")
let config = NSWorkspace.OpenConfiguration()
config.activates = true
let done = DispatchSemaphore(value: 0)
NSWorkspace.shared.openApplication(at: helper, configuration: config) { app, error in
    print(error.map { "helper did not start: \($0.localizedDescription)" } ?? "helper started: pid \(app?.processIdentifier ?? 0)")
    done.signal()
}
_ = done.wait(timeout: .now() + 10)
