import Foundation
import Darwin
import AIRuntime

// What a new agent copy gets besides its checkout (docs/WORKTREES.md), from the main work tree's root: the ignored files
// `.worktreeinclude` names (gitignore patterns), cloned in, then `.ai-illuminati.json`'s `worktreeSetup` run once in the
// copy. Neither file: nothing happens. Nothing here fails the copy: a failed setup keeps it, and what the agent must be
// told comes back as `note`.
enum CopySetup {
    struct Report: Equatable {
        var copied: [String] = [], refused: [String] = [], log: String?, failure: String?
        // For the agent's brief and its room; nil: nothing to tell.
        var note: String? {
            var parts: [String] = []
            if let failure { parts.append("[Copy setup failed] The project's worktreeSetup failed; the copy was kept and your order starts anyway. Log: \(log ?? "(none)")\n" + failure) }
            if !refused.isEmpty { parts.append("[Copy setup] .worktreeinclude: not copied: " + refused.prefix(20).joined(separator: ", ") + (refused.count > 20 ? ", …" : "")) }
            return parts.isEmpty ? nil : parts.joined(separator: "\n")
        }
    }
    static let mostFiles = 5000
    static let defaultTimeout: TimeInterval = 600
    static let logName = "ai-illuminati-setup.log"

    static func prepare(main: String, copy: String, token: DebateCancellation?) -> Report {
        var report = Report()
        (report.copied, report.refused) = include(main: main, copy: copy, token: token)
        (report.log, report.failure) = setup(main: main, copy: copy, token: token)
        return report
    }

    // A regular file at the root itself, not a link (it could lead out of the project).
    private static func rootFile(_ root: String, _ name: String) -> Data? {
        let path = root + "/" + name
        guard (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeRegular else { return nil }
        return FileManager.default.contents(atPath: path).flatMap { $0.count < 256_000 ? $0 : nil }
    }
    private static func inside(_ path: String, _ root: String) -> Bool { path == root || path.hasPrefix(root + "/") }
    private static func real(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }
    private static func git(_ args: [String], _ root: String, _ token: DebateCancellation?) -> ProjectProcess.Reply? {
        try? ProjectProcess.gitReply(["-c", "core.quotePath=false"] + args, root: root, token: token, timeout: 120)
    }

    // Untracked files the patterns match (ls-files -o: tracked ones are already in the copy) that the repository also
    // ignores (ls-files --exclude-standard), copied with clonefile, else a plain copy. Refused: `..`, `.git/`, a folder on either side that
    // resolves out of its tree, a link that is absolute (it would lead the copy back to the main folder) or leaves the
    // project, anything but a file or link. A file already in the copy stays as it is.
    static func include(main: String, copy: String, token: DebateCancellation?) -> (copied: [String], refused: [String]) {
        guard rootFile(main, ".worktreeinclude") != nil,
              let listed = git(["ls-files", "-z", "--others", "--ignored", "--exclude-from=" + main + "/.worktreeinclude"], main, token), listed.status == 0 else { return ([], []) }
        let matched = listed.output.split(separator: "\0").map(String.init).filter { !$0.isEmpty }
        var ignored: Set<String> = []
        for start in stride(from: 0, to: matched.count, by: 200) {
            let chunk = Array(matched[start..<min(start + 200, matched.count)])
            // Those of them the repository's own rules ignore (check-ignore refuses the literal pathspecs git runs with).
            guard let r = git(["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--"] + chunk, main, token), r.status == 0 else { continue }
            ignored.formUnion(r.output.split(separator: "\0").map(String.init))
        }
        let fm = FileManager.default, mainReal = real(main), copyReal = real(copy)
        var copied: [String] = [], refused: [String] = []
        for rel in matched where ignored.contains(rel) {
            if copied.count >= mostFiles { refused.append("(more than \(mostFiles) files; the rest)"); break }
            let parts = rel.split(separator: "/", omittingEmptySubsequences: false)
            guard !rel.hasPrefix("/"), !rel.hasSuffix("/"), parts.first != ".git", !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { refused.append(rel + " (path)"); continue }
            let source = main + "/" + rel, target = copy + "/" + rel, folder = (rel as NSString).deletingLastPathComponent
            guard inside(real(main + "/" + folder), mainReal) else { refused.append(rel + " (outside the project)"); continue }
            var info = stat()
            guard lstat(source, &info) == 0 else { continue }
            var link: String?
            switch info.st_mode & S_IFMT {
            case S_IFREG: break
            case S_IFLNK:
                guard let to = try? fm.destinationOfSymbolicLink(atPath: source), !to.hasPrefix("/"),
                      inside(URL(fileURLWithPath: main + "/" + folder).appendingPathComponent(to).standardizedFileURL.path, mainReal),
                      inside(real(source), mainReal) else { refused.append(rel + " (link leaves the project)"); continue }
                link = to
            default: refused.append(rel + " (not a file)"); continue
            }
            var there = stat()
            if lstat(target, &there) == 0 { continue }
            // The deepest folder the copy already has must be in the copy (a tracked link to elsewhere) before any is made.
            var existing = copy + "/" + folder
            while !fm.fileExists(atPath: existing) { existing = (existing as NSString).deletingLastPathComponent }
            guard inside(real(existing), copyReal) else { refused.append(rel + " (outside the copy)"); continue }
            do {
                try fm.createDirectory(atPath: copy + "/" + folder, withIntermediateDirectories: true)
                guard inside(real(copy + "/" + folder), copyReal) else { refused.append(rel + " (outside the copy)"); continue }
                if clonefile(source, target, UInt32(CLONE_NOFOLLOW)) != 0 {
                    if let link { try fm.createSymbolicLink(atPath: target, withDestinationPath: link) } else { try fm.copyItem(atPath: source, toPath: target) }
                }
                copied.append(rel)
            } catch { refused.append(rel + " (copy failed)") }
        }
        return (copied, refused)
    }

    // `worktreeSetup`: one shell command or a list, run in order by a login zsh in the copy with the guarded environment
    // (no inherited credentials, the app's Git and rm shims), stopping at the first that fails; `worktreeSetupTimeout`
    // (seconds, default 600, at most 3600) bounds them all. The output goes to the copy's own Git folder
    // (<git dir>/ai-illuminati-setup.log), not its work tree, so the copy stays clean; it goes with the copy.
    static func setup(main: String, copy: String, token: DebateCancellation?) -> (log: String?, failure: String?) {
        guard let data = rootFile(main, ".ai-illuminati.json"),
              let config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let raw = config["worktreeSetup"] else { return (nil, nil) }
        let gitDir = git(["rev-parse", "--absolute-git-dir"], copy, token).flatMap { $0.status == 0 ? $0.output.trimmingCharacters(in: .whitespacesAndNewlines) : nil }
        let log = gitDir.map { $0 + "/" + logName }
        var text = "", failure: String?
        let commands = (raw as? String).map { [$0] } ?? (raw as? [String]) ?? []
        let timeout = min(max((config["worktreeSetupTimeout"] as? NSNumber)?.doubleValue ?? defaultTimeout, 1), 3600), deadline = Date().addingTimeInterval(timeout)
        if commands.isEmpty || commands.contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            text = "worktreeSetup must be a command or a list of commands.\n"; failure = text
        }
        for command in commands where failure == nil {
            text += "$ " + command + "\n"
            do {
                let reply = try ProjectProcess.run("/bin/zsh", ["-lc", command], cwd: copy, token: token, deadline: deadline, guarded: true,
                                                   extra: ["AI_ILLUMINATI_PROJECT_ROOT": main, "AI_ILLUMINATI_COPY": copy])
                text += reply.output + (reply.output.hasSuffix("\n") || reply.output.isEmpty ? "" : "\n") + "[exit \(reply.status)]\n"
                if reply.status != 0 { failure = "exit \(reply.status)" }
            } catch {
                text += error.localizedDescription + " (timeout \(Int(timeout)) s)\n"; failure = "stopped or timed out"
            }
        }
        if let log { try? Data(text.utf8).write(to: URL(fileURLWithPath: log)) }
        guard let failure else { return (log, nil) }
        let tail = text.split(separator: "\n", omittingEmptySubsequences: false).suffix(40).joined(separator: "\n")
        return (log, "(\(failure)) Last lines:\n" + String(tail.suffix(3000)))
    }
}
