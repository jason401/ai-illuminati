import Foundation
import AIAccounts

// No text, window metadata, audio, coordinates or images. Keep the current and previous 2 MiB on this Mac.
struct EyeTiming: Encodable {
    let kind: String
    let visionMS, prefillMS, decodeMS, tokens, decisionMS: Int
    var executionMS: Int?
    var approvalMS = 0
    var ttfaMS, callTTFAMS: Int?                 // 7/9: the goal's first action after its request; a cloud call's after its start
    var executed = false
    static let queue = DispatchQueue(label: "eye.timing", qos: .utility)
    func write() { Self.append(self) }
    static func append<Row: Encodable>(_ row: Row) {
        queue.async {
            let folder = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("Library/Logs/AI Illuminati")
            let file = folder.appendingPathComponent("eye.jsonl")
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                if (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 >= 2_097_152 {
                    let old = folder.appendingPathComponent("eye.previous.jsonl")
                    if fm.fileExists(atPath: old.path) { try fm.removeItem(at: old) }
                    try fm.moveItem(at: file, to: old)
                }
                if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: JSONEncoder().encode(row) + Data([10]))
            } catch { NSLog("Eye timing log unavailable") }
        }
    }
}

/// How late the main thread ran Eye's probe, over the last 5 minutes, alone and while a chat streams (the plan's §13).
struct EyeLagRow: Encodable {
    var kind = "main_lag"
    let p50MS, p95MS, maxMS, samples: Int
    let chatP95MS, chatMaxMS, chatSamples: Int
}
