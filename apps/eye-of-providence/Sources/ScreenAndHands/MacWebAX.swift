import AppKit
import ApplicationServices

// V1 · Kamil K13. Measure on the same ten pages at fixed zoom, display, goal and
// mark limit. For each cold load record AX-only mark count and whether the known
// target is among them, before enabling and after growth. Compare paired counts,
// target hits / 10 and elapsed time. Use separate loads, no OCR or real clicks.
struct WebAXSetting {
    let attribute: String
    private(set) var changed = false

    static func attribute(bundle: String, electron: Bool) -> String? {
        if electron { return "AXManualAccessibility" }
        let browsers = ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
                        "org.chromium.Chromium", "com.microsoft.edgemac", "com.brave.Browser",
                        "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera"]
        return browsers.contains(bundle) ? "AXEnhancedUserInterface" : nil
    }

    mutating func enable(previous: Bool?, set: (Bool) -> Bool) {
        guard !changed, previous != true else { return }
        // Some Electron apps implement only the setter. Their unset state is off.
        changed = set(true)
    }

    mutating func restore(set: (Bool) -> Bool) {
        if changed && set(false) { changed = false }
    }
}

// V2 · Kamil K14. A notification always discards the snapshot, regardless of age.
// A recently reporting app can use the longer TTL. Silent apps get the short one.
struct AXListCache<Value> {
    private var values: [pid_t: (value: Value, until: TimeInterval)] = [:]
    private var activity: [pid_t: TimeInterval] = [:]

    mutating func invalidate(_ pid: pid_t, at now: TimeInterval) {
        values[pid] = nil
        activity[pid] = now
    }
    mutating func save(_ value: Value, for pid: pid_t, at now: TimeInterval) {
        let active = activity[pid].map { now - $0 < 2 } ?? false
        values[pid] = (value, now + (active ? 10 : 2))
    }
    mutating func load(_ pid: pid_t, at now: TimeInterval) -> Value? {
        guard let entry = values[pid], now < entry.until else { values[pid] = nil; return nil }
        return entry.value
    }
}

@MainActor final class MacWebAX {
    static let shared = MacWebAX()
    struct List {
        let window: AXUIElement
        let limit: Int
        let snapshot: MacControl.UISnapshot
    }
    private final class App {
        let running: NSRunningApplication
        let root: AXUIElement
        var scopes: Set<UUID> = []
        var setting: WebAXSetting?
        var observer: AXObserver?
        var growing: Task<Void, Never>?

        init(_ running: NSRunningApplication) {
            self.running = running
            root = AXUIElementCreateApplication(running.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.15)
        }

        func set(_ name: String, _ flag: Bool) -> Bool {
            AXUIElementSetAttributeValue(root, name as CFString, flag ? kCFBooleanTrue : kCFBooleanFalse) == .success
        }

        func close() {
            growing?.cancel()
            if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
            if !running.isTerminated, var setting {
                let attribute = setting.attribute
                setting.restore { set(attribute, $0) }
                self.setting = setting
            }
        }
    }

    private var apps: [pid_t: App] = [:]
    private var cache = AXListCache<List>()
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func prepare(_ app: NSRunningApplication, scopes: Set<UUID>) {
        guard !scopes.isEmpty, EyeHands.allowedApp(app.bundleIdentifier), AXIsProcessTrusted() else { return }
        let pid = app.processIdentifier
        if let existing = apps[pid], !existing.running.isTerminated {
            existing.scopes.formUnion(scopes)
            return
        }
        apps[pid]?.close()
        cache.invalidate(pid, at: -.infinity)
        let entry = App(app)
        entry.scopes = scopes
        apps[pid] = entry
        observe(entry, pid: pid)
        let electron = app.bundleURL.map {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
        } ?? false
        guard let name = WebAXSetting.attribute(bundle: app.bundleIdentifier ?? "", electron: electron) else { return }
        var setting = WebAXSetting(attribute: name)
        var prior: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(entry.root, name as CFString, &prior)
        guard status == .success || status == .attributeUnsupported || status == .noValue else { return }
        setting.enable(previous: prior as? Bool) { entry.set(name, $0) }
        entry.setting = setting
        guard setting.changed else { return }
        entry.growing = Task { [weak entry] in
            let worker = Task.detached(priority: .userInitiated) { await Self.waitForGrowth(pid) }
            await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
            guard !Task.isCancelled, let entry, self.apps[pid] === entry else { return }
            self.cache.invalidate(pid, at: -.infinity)
            entry.growing = nil
        }
    }

    func release(_ scope: UUID) {
        for (pid, entry) in apps where entry.scopes.remove(scope) != nil && entry.scopes.isEmpty {
            entry.close()
            apps[pid] = nil
            cache.invalidate(pid, at: -.infinity)
        }
        if apps.isEmpty { cache = AXListCache<List>() }
    }

    func wait(_ pid: pid_t) async { await apps[pid]?.growing?.value }
    func growing(_ pid: pid_t) -> Bool { apps[pid]?.growing != nil }

    // Sample the web subtree, not the (often constant) number of top-level windows.
    private nonisolated static func waitForGrowth(_ pid: pid_t) async {
        let end = ProcessInfo.processInfo.systemUptime + 3
        let root = AXUIElementCreateApplication(pid)
        var previous = 0, stable = 0
        while !Task.isCancelled && ProcessInfo.processInfo.systemUptime < end {
            var visited = 0, count = 0
            func sample(_ element: AXUIElement, web: Bool) {
                let left = end - ProcessInfo.processInfo.systemUptime
                guard left > 0.001, !Task.isCancelled, visited < 256 else { return }
                visited += 1
                AXUIElementSetMessagingTimeout(element, Float(min(left, 0.05)))
                let inside = web || MacControl.ax(element, kAXRoleAttribute) as? String == "AXWebArea"
                if inside { count += 1 }
                guard ProcessInfo.processInfo.systemUptime < end else { return }
                var children: CFArray?
                if AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, 64, &children) == .success {
                    for child in children as? [AXUIElement] ?? [] where visited < 256 { sample(child, web: inside) }
                }
            }
            AXUIElementSetMessagingTimeout(root, 0.05)
            if let window = MacControl.related(root, kAXFocusedWindowAttribute) { sample(window, web: false) }
            stable = count > 1 && count == previous ? stable + 1 : 0
            if stable >= 2 { return }
            previous = count
            let remaining = end - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return }
            try? await Task.sleep(nanoseconds: UInt64(min(remaining, 0.1) * 1_000_000_000))
        }
    }

    private func observe(_ entry: App, pid: pid_t) {
        var observer: AXObserver?
        guard AXObserverCreate(pid, { observer, _, _, _ in
            // This source is scheduled only on the main run loop. Invalidate before the next read.
            MainActor.assumeIsolated { MacWebAX.shared.changed(observer) }
        }, &observer) == .success, let observer else { return }
        let names = ["AXFocusedWindowChanged", "AXFocusedUIElementChanged", "AXWindowCreated", "AXUIElementDestroyed",
                     "AXValueChanged", "AXTitleChanged", "AXSelectedChildrenChanged", "AXSelectedRowsChanged",
                     "AXLayoutChanged", "AXMoved", "AXResized"]
        for name in names { AXObserverAddNotification(observer, entry.root, name as CFString, nil) }
        entry.observer = observer
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    private(set) var lastChange = Date.distantPast
    private func changed(_ observer: AXObserver) {
        lastChange = Date()
        if let pid = apps.first(where: { $0.value.observer === observer })?.key { cache.invalidate(pid, at: now) }
    }

    func cached(_ pid: pid_t, window: AXUIElement, limit: Int) -> MacControl.UISnapshot? {
        guard let app = apps[pid], !app.running.isTerminated, app.growing == nil,
              let list = cache.load(pid, at: now), list.limit == limit, CFEqual(window, list.window) else { return nil }
        return list.snapshot
    }

    func store(_ snapshot: MacControl.UISnapshot, pid: pid_t, window: AXUIElement, limit: Int) {
        guard snapshot.complete, apps[pid] != nil, !growing(pid) else { return }
        cache.save(List(window: window, limit: limit, snapshot: snapshot), for: pid, at: now)
    }
}
