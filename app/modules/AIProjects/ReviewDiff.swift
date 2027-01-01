import Foundation
import AILocalization

// Turn endpoints are Git refs or recorded object IDs (a clean legacy backup only recorded HEAD).
public enum DiffSource: Codable, Hashable, Sendable {
    case turn(start: String, end: String? = nil)
    case twoTurns(String, String)
    case orderRun(base: String)
    case subRoom(base: String, branch: String)
    case workingTree
    case commit(String)
    case range(String, String)
}

public struct DiffLine: Sendable {
    public enum Kind: Sendable { case context, add, del }
    public let kind: Kind
    public let oldLine: Int?, newLine: Int?
    public let text: String
}

public struct DiffHunk: Sendable {
    public let header: String
    public let oldStart: Int, oldCount: Int, newStart: Int, newCount: Int
    public internal(set) var lines: [DiffLine] = []
}

public struct DiffFile: Sendable {
    public enum Status: String, Sendable { case added = "A", modified = "M", deleted = "D", renamed = "R" }
    public let path: String, oldPath: String?
    public let status: Status
    public let binary: Bool
    public let added: Int, removed: Int
    public internal(set) var truncated = false
    public internal(set) var hunks: [DiffHunk] = []
    var patch = ""
    var oldObject = ""

    // Git omits unchanged runs. Read only the requested page from the original blob, even after
    // a rename, branch move or another working-tree edit. Never read the current file for context.
    public func context(root: String, oldStart: Int, newStart: Int, count: Int) throws -> [DiffLine] {
        guard !binary, oldStart > 0, newStart > 0, count > 0, !oldObject.isEmpty else { return [] }
        var number = 1, bytes = 0, partial = Data(), result: [DiffLine] = []
        func finishLine() {
            if number >= oldStart {
                if partial.last == 13 { partial.removeLast() }
                result.append(DiffLine(kind: .context, oldLine: number, newLine: newStart + result.count,
                                       text: String(decoding: partial, as: UTF8.self)))
                partial.removeAll(keepingCapacity: true)
            }
            number += 1
        }
        let reply = try ProjectProcess.gitReply(["cat-file", "blob", oldObject], root: root, stdout: { chunk in
            var rest = chunk[...]
            while !rest.isEmpty && result.count < count && bytes <= ReviewDiffParser.limit {
                let end = rest.firstIndex(of: 10) ?? rest.endIndex
                if number >= oldStart {
                    bytes += end - rest.startIndex + 1
                    if bytes > ReviewDiffParser.limit { return }
                    partial.append(contentsOf: rest[..<end])
                }
                if end == rest.endIndex { return }
                finishLine()
                rest = rest[(end + 1)...]
            }
        })
        guard reply.status == 0, bytes <= ReviewDiffParser.limit else {
            throw ProjectError.make(L("이전 파일의 줄을 읽지 못했어요.", "Could not load the original lines."))
        }
        if !partial.isEmpty { finishLine() }
        return result
    }
}

public struct ReviewDiff: Sendable {
    public let files: [DiffFile]

    public var stat: String {
        var rows = files.map { file in
            let path = (file.oldPath.map { $0 + " → " } ?? "") + file.path
            let counts = file.binary ? "binary" : "+\(file.added) -\(file.removed)"
            return "\(file.status.rawValue) \(path) | \(counts)"
        }
        if !files.isEmpty {
            rows.append("\(files.count) files changed, \(files.reduce(0) { $0 + $1.added }) insertions(+), \(files.reduce(0) { $0 + $1.removed }) deletions(-)")
        }
        return rows.joined(separator: "\n")
    }

    // Keep Git's mode changes, rename headers and EOF markers for the AI. Stop joining at the caller's budget.
    public func patch(limit: Int) -> String {
        var result = ""
        for file in files {
            result += file.patch
            if file.truncated { result += "\n[File diff truncated]\n" }
            if result.count >= limit { return String(result.prefix(max(0, limit))) }
        }
        return result
    }

    // The tool handlers run on worker queues. UI callers should await this from a detached task.
    public static func load(_ source: DiffSource, root: String, paths: [String] = []) throws -> ReviewDiff {
        guard Thread.isMainThread else { return try read(source, root: root, paths: paths) }
        // Synchronous tool adapters can also be called directly (including by the test host).
        var result: Result<ReviewDiff, Error>!
        let work = DispatchWorkItem { result = Result { try read(source, root: root, paths: paths) } }
        DispatchQueue.global(qos: .userInitiated).async(execute: work)
        work.wait()
        return try result.get()
    }

    private static func read(_ source: DiffSource, root: String, paths: [String]) throws -> ReviewDiff {
        let manager = FileManager.default
        let temp = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var environment = ["GIT_OPTIONAL_LOCKS": "0", "LC_ALL": "C"]
        func git(_ args: [String], stdout: ((Data) -> Void)? = nil) throws -> String {
            var output = Data()
            let reply = try ProjectProcess.gitReply(args, root: root, extra: environment, stdout: stdout ?? { output.append($0.prefix(max(0, 65536 - output.count))) })
            guard reply.status == 0 else { throw ProjectError.make(L("Git 비교 실패", "Git comparison failed") + ": " + reply.output) }
            if output.last == 10 { output.removeLast() }
            return String(decoding: output, as: UTF8.self)
        }
        func resolve(_ ref: String) throws -> String {
            try git(["rev-parse", "--verify", "--end-of-options", ref + "^{commit}"])
        }

        let base: String?, tip: String?
        switch source {
        case .workingTree: (base, tip) = (nil, nil)
        case let .turn(start, end): (base, tip) = (try resolve(start), try end.map(resolve))
        case let .orderRun(start): (base, tip) = (try resolve(start), nil)
        case let .twoTurns(a, b), let .range(a, b), let .subRoom(a, b):
            (base, tip) = (try resolve(a), try resolve(b))
        case let .commit(sha):
            let commit = try resolve(sha)
            let parents = try git(["rev-list", "--parents", "-1", commit]).split(separator: " ")
            base = parents.count > 1 ? String(parents[1]) : try git(["hash-object", "-t", "tree", "--stdin"])
            tip = commit
        }

        var args = ["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--find-renames", "--submodule=short",
                    "--raw", "--no-abbrev", "--numstat", "-z", "--patch", "--unified=3"]
        defer { if tip == nil { try? manager.removeItem(at: temp) } }
        if let tip, let base {
            args += [base, tip]
        } else {
            // Start with the tracked set (including forced additions), then stage the actual folder only in our copy.
            guard try git(["rev-parse", "--show-prefix"]).isEmpty else {
                throw ProjectError.make(L("저장소 최상위 폴더가 필요해요.", "Expected the repository root."))
            }
            let index = try git(["rev-parse", "--path-format=absolute", "--git-path", "index"])
            try manager.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let scratch = temp.appendingPathComponent("index")
            if manager.fileExists(atPath: index) { try manager.copyItem(atPath: index, toPath: scratch.path) }
            // Don't leave untracked contents as dangling blobs in the repository either.
            let objects = try git(["rev-parse", "--path-format=absolute", "--git-path", "objects"])
            let privateObjects = temp.appendingPathComponent("objects")
            try manager.createDirectory(at: privateObjects, withIntermediateDirectories: false)
            environment["GIT_OBJECT_DIRECTORY"] = privateObjects.path
            // Git accepts C-quoted entries so a colon in the repository path is safe.
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            environment["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = String(decoding: try encoder.encode(objects), as: UTF8.self)
            environment["GIT_INDEX_FILE"] = scratch.path
            _ = try git(["add", "-A", "--"])
            args.append("--cached")
            if let base { args.append(base) }  // No base: Git compares to HEAD, or the empty tree before the first commit.
        }
        let parser = ReviewDiffParser()
        _ = try git(args + ["--"] + paths, stdout: parser.consume)
        return try parser.finish()
    }
}

// Git emits all raw records, then all numstats, then patches in the same order. Never split a quoted patch
// header to discover a path. A rename has two NUL-terminated paths in both lists.
final class ReviewDiffParser {
    static let limit = 1_048_576
    private var records: [String] = []
    private var pending = Data()
    private var files: [DiffFile] = []
    private var typeChanges = Set<Int>()
    private var index = -1
    private var patch = Data()
    private var readingPatch = false
    private var oversized = false
    private var invalid = false

    func consume(_ chunk: Data) {
        var bytes = chunk[...]
        while !bytes.isEmpty && !invalid {
            let delimiter: UInt8 = readingPatch ? 10 : 0
            let end = bytes.firstIndex(of: delimiter) ?? bytes.endIndex
            let room = Self.limit - pending.count
            pending.append(bytes[..<end].prefix(room))
            if end - bytes.startIndex > room { oversized = true }
            if end == bytes.endIndex { return }
            bytes = bytes[(end + 1)...]
            if readingPatch {
                appendLine()
            } else if oversized {
                invalid = true
            } else if pending.isEmpty {
                readingPatch = true
                parseRecords()
            } else {
                records.append(String(decoding: pending, as: UTF8.self))
            }
            pending.removeAll(keepingCapacity: true)
            oversized = false
        }
    }

    private func parseRecords() {
        var raw: [(String, String?, String, String)] = []
        var fields = records.makeIterator()
        var next = fields.next()
        while let header = next, header.hasPrefix(":") {
            let columns = header.split(separator: " ")
            guard columns.count == 5, let code = columns.last?.first, let first = fields.next() else { invalid = true; return }
            let rename = code == "R"
            guard let path = rename ? fields.next() : first else { invalid = true; return }
            raw.append((String(code), rename ? first : nil, path, String(columns[2])))
            next = fields.next()
        }
        for (code, old, path, object) in raw {
            guard let row = next else { invalid = true; return }
            let stat = row.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard stat.count == 3 else { invalid = true; return }
            if let old {
                guard stat[2].isEmpty, fields.next() == old, fields.next() == path else { invalid = true; return }
            } else if stat[2] != path { invalid = true; return }
            let binary = stat[0] == "-" && stat[1] == "-"
            guard let added = binary ? 0 : Int(stat[0]), let removed = binary ? 0 : Int(stat[1]) else { invalid = true; return }
            // A type change has one raw entry but Git prints a deletion patch followed by an addition.
            if code == "T" { typeChanges.insert(files.count) }
            files.append(DiffFile(path: path, oldPath: old, status: DiffFile.Status(rawValue: code) ?? .modified,
                                  binary: binary, added: added, removed: removed, oldObject: object))
            next = fields.next()
        }
        if next != nil { invalid = true }
        records.removeAll()
    }

    private func appendLine() {
        if pending.starts(with: "diff --git ".utf8) {
            if typeChanges.remove(index) == nil {
                finishFile()
                index += 1
            }
        }
        guard files.indices.contains(index) else { invalid = true; return }
        if oversized || patch.count + pending.count + 1 > Self.limit { files[index].truncated = true }
        if !files[index].truncated {
            patch.append(pending)
            patch.append(10)
        }
    }

    private func finishFile() {
        guard files.indices.contains(index) else { return }
        files[index].patch = String(decoding: patch, as: UTF8.self)
        if !files[index].binary { files[index].hunks = Self.hunks(patch) }
        patch.removeAll(keepingCapacity: true)
    }

    func finish() throws -> ReviewDiff {
        if readingPatch && !pending.isEmpty && !invalid { appendLine() }
        finishFile()
        guard !invalid, records.isEmpty, readingPatch || pending.isEmpty, index + 1 == files.count else {
            throw ProjectError.make(L("Git 비교 결과를 읽지 못했어요.", "Could not parse the Git diff."))
        }
        return ReviewDiff(files: files)
    }

    private static func hunks(_ patch: Data) -> [DiffHunk] {
        func span(_ field: Substring) -> (Int, Int)? {
            let parts = field.dropFirst().split(separator: ",")
            guard let first = parts.first, let start = Int(first) else { return nil }
            return (start, parts.count == 1 ? 1 : Int(parts[1]) ?? 0)
        }
        var result: [DiffHunk] = []
        var old = 0, new = 0, oldLeft = 0, newLeft = 0
        // Split on LF bytes so CRLF is handled independently of Swift grapheme boundaries.
        for bytes in patch.split(separator: 10) {
            let row = bytes.last == 13 ? bytes.dropLast() : bytes[...]
            if row.starts(with: "@@ ".utf8) {
                let header = String(decoding: row, as: UTF8.self)
                let fields = header.split(separator: " ", maxSplits: 3)
                guard fields.count == 4, let a = span(fields[1]), let b = span(fields[2]) else { continue }
                (old, oldLeft) = a
                (new, newLeft) = b
                result.append(DiffHunk(header: header, oldStart: old, oldCount: oldLeft, newStart: new, newCount: newLeft))
                continue
            }
            let kind: DiffLine.Kind
            switch row.first {
            case 32 where oldLeft > 0 && newLeft > 0: kind = .context
            case 43 where newLeft > 0: kind = .add
            case 45 where oldLeft > 0: kind = .del
            default: continue  // Includes "\ No newline at end of file".
            }
            let line = DiffLine(kind: kind, oldLine: kind == .add ? nil : old, newLine: kind == .del ? nil : new,
                                text: String(decoding: row.dropFirst(), as: UTF8.self))
            result[result.count - 1].lines.append(line)
            if kind != .add { old += 1; oldLeft -= 1 }
            if kind != .del { new += 1; newLeft -= 1 }
        }
        return result
    }
}
