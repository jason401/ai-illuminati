import AppKit
import AIAccounts

/// Local diagnostics never authorize a second model call. Only non-editable, non-sensitive
/// steps are eligible. Store structural marks, not their values or the model's free text.
struct EyeTrace: Codable {
    struct Mark: Codable {
        let number: Int, role: String, box: CGRect
    }
    let id: UUID
    let route: String, action: String, result: String
    let display: CGRect, marks: [Mark]
    let elapsedMS: Int
    static let enabledKey = "eyeTraceEnabled"
    static var directory: URL {
        URL(fileURLWithPath: AccountStore.home).appendingPathComponent("Library/Logs/AI Illuminati/EyeTrace", isDirectory: true)
    }
    static func allowed(enabled: Bool, bundle: String?, secure: Bool) -> Bool {
        guard enabled, !secure, let bundle, EyeHands.allowedApp(bundle), !MacControl.asksAlways(bundle) else { return false }
        return !["com.apple.mail", "com.apple.MobileSMS", "com.apple.Notes", "com.apple.iCal", "com.apple.reminders"].contains(bundle)
    }
    @MainActor static func record(id: UUID, route: String, action: String, result: String, display: CGRect,
                                  snapshot: EyeMarkSnapshot?, front: pid_t?, elapsedMS: Int) {
        guard UserDefaults.app.bool(forKey: enabledKey), let app = NSWorkspace.shared.frontmostApplication,
              front == app.processIdentifier, snapshot == nil || snapshot?.appPID == front,
              allowed(enabled: true, bundle: app.bundleIdentifier, secure: MacControl.secureFocus()) else { return }
        let marks = snapshot?.marks.map { Mark(number: $0.number, role: $0.role, box: $0.box) } ?? []
        let row = EyeTrace(id: id, route: route, action: action, result: result, display: display,
                           marks: marks, elapsedMS: elapsedMS)
        EyeTiming.queue.async { try? row.save(in: directory) }
    }
    static func prune(in folder: URL, now: Date = Date()) {
        let fm = FileManager.default
        guard (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for url in files where url.pathExtension == "json" && UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil {
            guard let info = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  info.isRegularFile == true, info.isSymbolicLink == false, let date = info.contentModificationDate,
                  now.timeIntervalSince(date) >= 7 * 86400 else { continue }
            try? fm.removeItem(at: url)
        }
    }
    func save(in folder: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { return }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        Self.prune(in: folder)
        let path = folder.appendingPathComponent(id.uuidString + ".json").path
        let data = try JSONEncoder().encode(self)
        let fd = open(path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do { try handle.write(contentsOf: data); try handle.close() }
        catch { try? fm.removeItem(atPath: path); throw error }
    }
}

/// Uses one clock across the detached model worker, the CLI reader and the main actor.
/// Missing events stay nil (a whole-answer provider has no first-token observation).
final class EyeCallTiming: @unchecked Sendable {
    private let start = ProcessInfo.processInfo.systemUptime
    private let lock = NSLock()
    private var row: Row
    struct Row: Encodable {
        let kind = "cloud_call"
        let stepID: UUID
        var launchMS, firstTokenMS, resultMS, exitMS: Int?
    }
    init(_ id: UUID) { row = Row(stepID: id) }
    func event(_ name: String) {
        let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        lock.withLock {
            switch name {
            case "launch": row.launchMS = row.launchMS ?? ms
            case "first": row.firstTokenMS = row.firstTokenMS ?? ms
            case "result": row.resultMS = row.resultMS ?? ms
            case "exit": row.exitMS = ms
            default: break
            }
        }
    }
    var value: Row { lock.withLock { row } }
}
