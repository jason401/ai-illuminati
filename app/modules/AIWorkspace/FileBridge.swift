import Foundation
import AIRuntime

// The app's file bridge (workspace_mcp.py) as a running MCP server that Swift calls tool by tool: a local model with
// hands (AIRuntime's LocalHands) gets its files through it, so the folder rules, the backup check and the app tools
// it forwards (project_run, git_diff) are the ones the CLIs get from the same script. One message per line (JSON-RPC).
public final class WorkspaceFileBridge {
    let process = Process(), input = Pipe(), output = Pipe()
    var buffer = Data(), next = 1
    let lock = NSLock()
    let cleanup: () -> Void
    public private(set) var listed: [[String: Any]] = []   // the tools it offers (name, description, inputSchema)
    public var offered: [String] { listed.compactMap { $0["name"] as? String } }

    // `command` and `arguments` start the server (python3 workspace_mcp.py MANIFEST); `cleanup` runs after it ends.
    public init(command: String, arguments: [String], cancellation: DebateCancellation? = nil, cleanup: @escaping () -> Void = {}) throws {
        self.cleanup = cleanup
        process.executableURL = URL(fileURLWithPath: command)
        process.arguments = arguments
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        try process.run()
        cancellation?.attach(process)
        do {
            _ = try request("initialize", ["protocolVersion": "2024-11-05", "capabilities": [:], "clientInfo": ["name": "ai-illuminati-local", "version": "1"]])
            listed = try request("tools/list", [:])["tools"] as? [[String: Any]] ?? []
        } catch { close(); throw error }
    }

    func request(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        let id = next; next += 1
        let message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        // The throwing write: SIGPIPE is ignored, so a bridge that stopped is EPIPE, which the old write(_:) raises as an exception.
        try input.fileHandleForWriting.write(contentsOf: try JSONSerialization.data(withJSONObject: message) + Data("\n".utf8))
        while true {
            if let end = buffer.firstIndex(of: 10) {
                let line = buffer[..<end]; buffer.removeSubrange(...end)
                guard let reply = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any], reply["id"] as? Int == id else { continue }
                if let error = reply["error"] as? [String: Any] {
                    throw NSError(domain: "mcp", code: 1, userInfo: [NSLocalizedDescriptionKey: error["message"] as? String ?? "MCP error"])
                }
                return reply["result"] as? [String: Any] ?? [:]
            }
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { throw NSError(domain: "mcp", code: 2, userInfo: [NSLocalizedDescriptionKey: "the file bridge stopped"]) }
            buffer.append(chunk)
        }
    }

    // One tool by the bridge's own name: its text and its error flag (a bridge that stopped is an error too).
    public func call(_ name: String, _ arguments: [String: Any]) -> LocalAgent.Output {
        do {
            let result = try request("tools/call", ["name": name, "arguments": arguments])
            let text = (result["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            return LocalAgent.Output(text, failed: result["isError"] as? Bool ?? false)
        } catch {
            let message = String(decoding: (try? JSONSerialization.data(withJSONObject: ["error": error.localizedDescription])) ?? Data(), as: UTF8.self)
            return LocalAgent.Output(message, failed: true)
        }
    }

    public func close() {
        try? input.fileHandleForWriting.close()
        if process.isRunning {
            let deadline = Date().addingTimeInterval(5)
            while process.isRunning && Date() < deadline { usleep(20_000) }
            if process.isRunning { process.terminate() }
        }
        process.waitUntilExit()
        cleanup()
    }
}

extension WorkspaceInvocation {
    // The bridge of this answer's folders with the rules prepare() writes for the CLIs (read only, or writes after
    // the backup), started in `directory`. Its manifest file is removed when it closes.
    public func fileBridge(in directory: URL, tools: WorkspaceTools, cancellation: DebateCancellation? = nil) throws -> WorkspaceFileBridge {
        let (command, arguments) = try prepare(in: directory, tools: tools)
        let manifest = arguments.last.map { URL(fileURLWithPath: $0) }
        return try WorkspaceFileBridge(command: command, arguments: ["-I"] + arguments, cancellation: cancellation) {
            if let manifest { try? FileManager.default.removeItem(at: manifest) }
        }
    }

    // Whether this answer may change files at all: a level above view (after the backup), or a folder of its own.
    public var writes: Bool { level != .view || binding.roots.contains { $0.directory && $0.writable == true } }
}
