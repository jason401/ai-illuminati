import AppKit
import AIAccounts

/// M1: one step of a goal, kept only when the user turns it on (`defaults write local.aiilluminati eyeTraceEnabled
/// -bool true`), for the replay command (tools/bench/eye_replay.sh) to send again what the user picks. 0600 files in a
/// 0700 folder, gone after 7 days, never for sensitive apps or a password field (at the look and at the action). What it
/// holds: the request, the controls' roles, names and boxes (never their values, nor a value standing in for a missing
/// name), and for a cloud step what the model read and answered and the screen it was sent (<id>.png beside <id>.json):
/// those show what was on the screen, typed text included. The lane, the action and its result. Recording never calls a model.
struct EyeTrace: Codable {
    struct Mark: Codable, Equatable {
        let number: Int, role: String, label: String, box: CGRect
    }
    let id: UUID
    var at = Date()
    var goal = ""
    let route: String, action: String, result: String
    var why = ""
    var mark: Int?
    let display: CGRect, marks: [Mark]
    var note: String?, answer: String?
    var prompt: String?                         // M4: the whole text the cloud model got, for the replay command
    let elapsedMS: Int
    static let enabledKey = "eyeTraceEnabled"
    static var on: Bool { UserDefaults.app.bool(forKey: enabledKey) }
    static var directory: URL {
        URL(fileURLWithPath: AccountStore.home).appendingPathComponent("Library/Logs/AI Illuminati/EyeTrace", isDirectory: true)
    }
    static func allowed(enabled: Bool, bundle: String?, secure: Bool) -> Bool {
        guard enabled, !secure, let bundle, EyeHands.allowedApp(bundle), !MacControl.asksAlways(bundle) else { return false }
        return !["com.apple.mail", "com.apple.MobileSMS", "com.apple.Notes", "com.apple.iCal", "com.apple.reminders"].contains(bundle)
    }
    /// The marks as kept: a text field's name is kept, its value never (EyeMark.value is left out).
    static func marks(_ snapshot: EyeMarkSnapshot?) -> [Mark] {
        snapshot?.marks.map { m in
            Mark(number: m.number, role: m.role, label: m.value != nil && m.label == m.value ? "" : String(m.label.prefix(60)), box: m.box)
        } ?? []
    }
    @MainActor static func record(_ row: EyeTrace, png: Data?, snapshot: EyeMarkSnapshot?, front: pid_t?) {
        guard UserDefaults.app.bool(forKey: enabledKey), let app = NSWorkspace.shared.frontmostApplication,
              front == app.processIdentifier, snapshot == nil || snapshot?.appPID == front,
              allowed(enabled: true, bundle: app.bundleIdentifier, secure: MacControl.secureFocus()) else { return }
        EyeTiming.queue.async { try? row.save(in: directory, png: png) }
    }
    /// M4: the cloud prompt of a step, from EyeController's call until the step is recorded (the last 8, only while on).
    private static let promptLock = NSLock()
    nonisolated(unsafe) private static var prompts: [(id: UUID, text: String)] = []
    static func sent(_ id: UUID, prompt: String) {
        guard UserDefaults.app.bool(forKey: enabledKey) else { return }
        promptLock.withLock { prompts = Array((prompts.filter { $0.id != id } + [(id, String(prompt.prefix(16000)))]).suffix(8)) }
    }
    static func takePrompt(_ id: UUID) -> String? {
        promptLock.withLock {
            guard let i = prompts.firstIndex(where: { $0.id == id }) else { return nil }
            return prompts.remove(at: i).text
        }
    }
    static func prune(in folder: URL, now: Date = Date()) {
        let fm = FileManager.default
        guard (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for url in files where ["json", "png"].contains(url.pathExtension) && UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil {
            guard let info = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  info.isRegularFile == true, info.isSymbolicLink == false, let date = info.contentModificationDate,
                  now.timeIntervalSince(date) >= 7 * 86400 else { continue }
            try? fm.removeItem(at: url)
        }
    }
    func save(in folder: URL, png: Data? = nil) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { return }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        Self.prune(in: folder)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try Self.write(try encoder.encode(self), to: folder.appendingPathComponent(id.uuidString + ".json").path)
        if let png { try Self.write(png, to: folder.appendingPathComponent(id.uuidString + ".png").path) }
    }
    private static func write(_ data: Data, to path: String) throws {
        let fd = open(path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do { try handle.write(contentsOf: data); try handle.close() }
        catch { try? FileManager.default.removeItem(atPath: path); throw error }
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
