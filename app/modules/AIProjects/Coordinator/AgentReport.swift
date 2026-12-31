import Foundation
import AIRuntime

// What an agent says at the end of its answer, in a fixed block (the coordinator's brief asks for it):
//   [report]
//   status: done | blocked | failed
//   commit: <sha or none>
//   changed: a.swift, b.swift
//   tests: <command> pass|fail, …
//   unsure: …
//   outside: <what must change outside the scope>
//   [/report]
// Only the last block counts. No block or a broken one: status unknown. The answer's last 8000 characters are always kept.
public struct AgentReport: Codable, Equatable {
    public enum Status: String, Codable { case done, blocked, failed, unknown }
    public struct Test: Codable, Equatable {
        public var command: String
        public var passed: Bool?              // nil: neither pass nor fail was written
    }
    public var status: Status = .unknown
    public var commit: String?
    public var changed: [String] = []
    public var tests: [Test] = []
    public var unsure: String?
    public var outside: String?
    public var raw: String

    public static let rawLimit = 8000

    public static func parse(_ text: String) -> AgentReport {
        var report = AgentReport(raw: String(text.suffix(rawLimit)))
        guard let open = text.range(of: "[report]", options: [.backwards, .caseInsensitive]) else { return report }
        guard let close = text.range(of: "[/report]", options: .caseInsensitive, range: open.upperBound..<text.endIndex) else { return report }
        for line in text[open.upperBound..<close.lowerBound].split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            let list = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            switch key {
            case "status": report.status = Status(rawValue: value.lowercased()) ?? .unknown
            case "commit": report.commit = value.isEmpty || value.lowercased() == "none" ? nil : value
            case "changed": report.changed = list.filter { $0.lowercased() != "none" }
            case "tests":
                report.tests = list.filter { $0.lowercased() != "none" }.map { item in
                    var words = item.split(separator: " ").map(String.init)
                    let last = words.last?.lowercased()
                    let passed: Bool? = last == "pass" || last == "passed" ? true : last == "fail" || last == "failed" ? false : nil
                    if passed != nil { words.removeLast() }
                    return Test(command: words.joined(separator: " "), passed: passed)
                }
            case "unsure": report.unsure = value.isEmpty || value.lowercased() == "none" ? nil : value
            case "outside": report.outside = value.isEmpty || value.lowercased() == "none" ? nil : value
            default: continue
            }
        }
        return report
    }
}

// What a step's paths may be. The same rule as a sub-room's owned files (SubWork.owns): a path, a folder ending in "/",
// or a glob matched by fnmatch without FNM_PATHNAME, so "*" and "**" both cross "/". An empty scope owns nothing.
public enum Scope {
    public static func matches(_ path: String, _ patterns: [String]) -> Bool { patterns.contains { SubWork.owns($0, path) } }

    // Two steps' scopes may touch the same file (they then run one after another). Plain paths and folders: one inside the
    // other. A glob: its literal start (before the first *, ? or [) against the other's, which errs on the side of overlap.
    public static func overlaps(_ a: [String], _ b: [String]) -> Bool { firstOverlap(a, b) != nil }
    // The first pair that overlaps (a's entry, b's entry), so a refusal can name the paths. Shared files (sharedList) are
    // the exception: the same listed file on both sides does not count, since git merges most added lines and a real
    // conflict comes back as a planned step. A folder or glob holding a shared file still overlaps.
    static func firstOverlap(_ a: [String], _ b: [String], shared: Set<String> = []) -> (String, String)? {
        for x in a {
            if let y = b.first(where: { overlaps(x, $0) && !(clean(x) == clean($0) && shared.contains(clean(x))) }) { return (x, y) }
        }
        return nil
    }

    // The shared files of a project, from its main work tree: one repo-relative file per line, "#" starts a comment.
    // Folders, globs and paths leaving the project are ignored and returned to be named. No file: none shared.
    static let sharedList = "tools/coordinator_shared.txt"
    static func shared(root: String) -> (files: Set<String>, ignored: [String]) {
        guard let text = try? String(contentsOfFile: root + "/" + sharedList, encoding: .utf8) else { return ([], []) }
        var files = Set<String>(), ignored: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let raw = line.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
            guard !raw.isEmpty else { continue }
            let path = clean(raw)
            var folder: ObjCBool = false
            if path.isEmpty || path.hasSuffix("/") || path.contains(where: { "*?[".contains($0) }) || path.hasPrefix("/") || path.split(separator: "/").contains("..")
                || FileManager.default.fileExists(atPath: root + "/" + path, isDirectory: &folder) && folder.boolValue {
                ignored.append(path.isEmpty ? raw : path)
            } else { files.insert(path) }
        }
        return (files, ignored)
    }

    private static func clean(_ p: String) -> String {
        let t = p.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("./") ? String(t.dropFirst(2)) : t
    }
    static func overlaps(_ a: String, _ b: String) -> Bool {
        func literal(_ p: String) -> String { String(p.prefix { !"*?[".contains($0) }) }
        let x = clean(a), y = clean(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        let gx = literal(x) != x, gy = literal(y) != y
        if !gx && !gy {
            let u = x.hasSuffix("/") ? String(x.dropLast()) : x, v = y.hasSuffix("/") ? String(y.dropLast()) : y
            return u == v || u.hasPrefix(v + "/") || v.hasPrefix(u + "/")
        }
        if !gx && SubWork.owns(y, x) || !gy && SubWork.owns(x, y) { return true }
        let px = literal(x), py = literal(y)
        return px.hasPrefix(py) || py.hasPrefix(px)
    }
}

// What the agent did, from Git instead of its own words: the commits after the step's base, the files they changed, those
// outside the step's scope, and whether something is left uncommitted.
public struct AgentCheck: Codable, Equatable {
    public var commits: [String]
    public var changed: [String]
    public var outside: [String]
    public var dirty: Bool

    // `head`: the step's own commit once it is known, so later work of other steps never counts as this one's.
    public static func compute(root: String, base: String, head: String = "HEAD", scope: [String], token: DebateCancellation? = nil) throws -> AgentCheck {
        func git(_ args: [String]) throws -> String { try ProjectProcess.git(args, root: root, token: token) }
        let commits = try git(["rev-list", "--reverse", base + ".." + head]).split(whereSeparator: \.isNewline).map(String.init)
        let changed = try git(["diff", "-z", "--name-only", "--no-renames", base + ".." + head]).split(separator: "\0").map(String.init).filter { !$0.isEmpty }
        let dirty = !(try git(["status", "--porcelain"])).isEmpty
        return AgentCheck(commits: commits, changed: changed, outside: changed.filter { !Scope.matches($0, scope) }, dirty: dirty)
    }
    // A handed-out step's check: in its own work tree while it has one (what it left uncommitted is there), else the main
    // work tree. nil: never handed out.
    public static func of(_ step: LedgerStep, root: String, token: DebateCancellation? = nil) throws -> AgentCheck? {
        guard let base = step.base else { return nil }
        if let tree = step.tree, FileManager.default.fileExists(atPath: tree.path) {
            return try compute(root: tree.path, base: base, head: step.commit ?? "HEAD", scope: step.scope, token: token)
        }
        return try compute(root: root, base: base, head: step.commit ?? step.tree.map { "refs/heads/" + $0.branch } ?? "HEAD", scope: step.scope, token: token)
    }
}
