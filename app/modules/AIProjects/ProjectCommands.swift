import Foundation
import AIRuntime
import AIWorkspace

// A named command of the project's `.ai-illuminati.json` (project_run, the coordinator's push gate): read once, approved
// by the caller, then run only when the file and the work tree are still as they were when it was read.
public enum ProjectCommands {
    public struct Prepared {
        public let name: String, executable: String, args: [String]
        let root: String, url: URL, config: Data, tree: [String: WorkspaceBackup.Stamp]
        public var line: String { executable + " " + args.joined(separator: " ") }
        public var identity: String { CommandIdentity.key(executable: executable, args: args, tree: root, config: config, permission: "user") }
    }

    public static func prepare(_ name: String, root: String) throws -> Prepared {
        let url = URL(fileURLWithPath: root).appendingPathComponent(".ai-illuminati.json")
        guard url.resolvingSymlinksInPath().path.hasPrefix(root + "/") else { throw ProjectError.make("Project config leaves the repository.") }
        guard let data = try? Data(contentsOf: url) else {
            throw ProjectError.make("No .ai-illuminati.json in the project yet. Create it with {\"version\":1,\"commands\":{\"\(name)\":{\"executable\":\"/absolute/path\",\"args\":[...]}}} and call project_run again; the user approves the exact command.")
        }
        guard data.count < 64_000, let config = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let commands = config["commands"] as? [String: [String: Any]], let command = commands[name],
              let exe = command["executable"] as? String, exe.hasPrefix("/"), let argv = command["args"] as? [String] else { throw ProjectError.make("Unknown or invalid named project command. Add it to .ai-illuminati.json (absolute executable, args array) and call project_run again.") }
        return Prepared(name: name, executable: exe, args: argv, root: root, url: url, config: data, tree: try ProjectWork.runStamps(root))
    }

    // One at a time per repository (ProjectWork.oneRun); refused when the config or the work tree changed since `prepare`.
    public static func run(_ prepared: Prepared, token: DebateCancellation?, deadline: Date, guarded: Bool,
                           waiting: () -> Void = {}, onLine: ((String) -> Void)? = nil) throws -> ProjectProcess.Reply {
        guard try Data(contentsOf: prepared.url) == prepared.config, try ProjectWork.runStamps(prepared.root) == prepared.tree else { throw ProjectError.make("Command changed after approval. Request it again.") }
        return try ProjectWork.oneRun(prepared.root, until: deadline, token: token, waiting: waiting) {
            let before = prepared.name == "test" ? cleanHead(prepared.root) : nil
            // A new run decides again: a failing rerun on the same SHA must not leave the older pass standing.
            if prepared.name == "test" { passLock.withLock { passes[prepared.root] = nil } }
            let reply = try ProjectProcess.run(prepared.executable, prepared.args, cwd: prepared.root, token: token, deadline: deadline, guarded: guarded, onLine: onLine)
            if let before, reply.status == 0, cleanHead(prepared.root) == before {
                passLock.withLock { passes[prepared.root] = Pass(sha: before, config: prepared.config, at: Date()) }
            }
            return reply
        }
    }

    // The full test (`test`) that exited 0 on a clean work tree whose HEAD did not move, by work tree, while the app runs:
    // the coordinator's push gate pushes that SHA without running the same test again (CoordinatorShip, docs/COORDINATOR.md).
    struct Pass: Equatable { let sha: String, config: Data, at: Date }
    static let passAge: TimeInterval = 6 * 3600
    private static let passLock = NSLock()
    private static var passes: [String: Pass] = [:]
    private static func cleanHead(_ root: String) -> String? {
        guard let status = try? ProjectProcess.git(["status", "--porcelain"], root: root), status.isEmpty else { return nil }
        return try? ProjectProcess.git(["rev-parse", "HEAD"], root: root)
    }
    // Did `test` with exactly this config pass at `sha` in this work tree lately?
    static func passed(_ prepared: Prepared, sha: String) -> Bool {
        guard let pass = passLock.withLock({ passes[prepared.root] }) else { return false }
        return prepared.name == "test" && pass.sha == sha && pass.config == prepared.config && Date().timeIntervalSince(pass.at) < passAge
    }
    static func forgetPasses() { passLock.withLock { passes = [:] } }
}
