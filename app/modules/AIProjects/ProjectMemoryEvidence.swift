import Foundation
import AIRuntime

// Project memory notes whose evidence is gone (memory plan 4-1): a [commit] the repository no longer reaches (a rebase,
// a force push) or a repository path (app/…, tools/…) no longer in the work tree. Only a sign, for the cleanup meeting
// and the Project memory screen: no note is changed here, since a rename is the usual cause.
public enum ProjectMemoryEvidence {
    public struct Missing: Equatable {
        public var commits: [String] = [], paths: [String] = []
        public var isEmpty: Bool { commits.isEmpty && paths.isEmpty }
        // The end of a cleanup line: "(evidence missing: commit abc1234 / path app/x.swift)".
        public var tag: String {
            let parts = [commits.isEmpty ? nil : "commit " + commits.joined(separator: ", "),
                         paths.isEmpty ? nil : "path " + paths.joined(separator: ", ")].compactMap { $0 }
            return parts.isEmpty ? "" : "(evidence missing: " + parts.joined(separator: " / ") + ")"
        }
    }

    private struct Checked { var head: String; var text: String; var commits: [String] }
    private static let lock = NSLock()
    private static var cache: [UUID: Checked] = [:]   // note id → the HEAD it was last checked at, and its missing commits

    // The active notes with something missing. `roots`: the project's Git work trees (none: nothing is checked). Commits
    // are checked once per note and HEAD, with one name-rev for all notes not checked yet; paths every time (no Git).
    // A repository Git cannot read marks nothing.
    public static func check(_ notes: [ProjectMemoryNote], roots: [String], token: DebateCancellation? = nil) -> [UUID: Missing] {
        let active = notes.filter { $0.state == .active }
        guard !roots.isEmpty, !active.isEmpty else { return [:] }
        let heads = roots.map { (try? ProjectProcess.git(["rev-parse", "--verify", "-q", "HEAD"], root: $0, token: token, timeout: 5)) ?? "" }
        let head = heads.joined(separator: " ")
        let ids = Set(notes.map { String($0.id.uuidString.prefix(8)).lowercased() })
        lock.lock(); let known = cache; lock.unlock()
        var wanted: [UUID: [String]] = [:]
        for note in active where known[note.id].map({ $0.head != head || $0.text != note.text }) ?? true {
            wanted[note.id] = commits(in: note, ids: ids)
        }
        let asked = Set(wanted.values.joined()).sorted()
        var reached = Set<String>(), read = asked.isEmpty
        if !asked.isEmpty {
            for (root, h) in zip(roots, heads) where !h.isEmpty && token?.isCancelled != true {
                // name-rev names each commit from any ref, "undefined" when none reaches it (or skips an unknown one).
                var ok = true
                for start in stride(from: 0, to: asked.count, by: 400) {
                    let part = Array(asked[start..<min(asked.count, start + 400)])
                    guard let reply = try? ProjectProcess.gitReply(["name-rev"] + part, root: root, token: token, timeout: 20),
                          reply.status == 0 else { ok = false; break }
                    for line in reply.output.split(separator: "\n") {
                        let words = line.split(separator: " ")
                        if words.count == 2, words[1] != "undefined" { reached.insert(String(words[0])) }
                    }
                }
                read = read || ok
            }
        }
        lock.lock()
        if read {
            for (id, list) in wanted {
                let text = active.first { $0.id == id }?.text ?? ""
                cache[id] = Checked(head: head, text: text, commits: list.filter { !reached.contains($0) }.map { String($0.prefix(10)) })
            }
        }
        let checked = cache
        lock.unlock()
        var found: [UUID: Missing] = [:]
        for note in active {
            let m = Missing(commits: read ? checked[note.id]?.commits ?? [] : [], paths: paths(in: note.text, roots: roots))
            if !m.isEmpty { found[note.id] = m }
        }
        return found
    }

    private static let bracket = try! NSRegularExpression(pattern: #"\[([^\[\]\n]*)\]"#)
    private static let hex = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9])[0-9A-Fa-f]{7,40}(?![A-Za-z0-9])"#)
    // A relative path of two parts or more, ASCII-bounded so Korean around it is fine; a glob or <placeholder> is none.
    private static let path = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_./~@:+-])[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.@+-]+)+/?(?![A-Za-z0-9_./*?<>{}\[@+-])"#)

    private static func matches(_ re: NSRegularExpression, _ text: String, group: Int = 0) -> [String] {
        re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range(at: group), in: text).map { String(text[$0]) } }
    }

    // The commits a note cites: an automatic log's full hashes, and hex words of 7–40 characters in [brackets] with at
    // least one letter (not a number or a date) that are not another note's 8-character id.
    static func commits(in note: ProjectMemoryNote, ids: Set<String>) -> [String] {
        var found = (note.commits ?? []).map { $0.lowercased() }
        for inside in matches(bracket, note.text, group: 1) {
            for word in matches(hex, inside).map({ $0.lowercased() }) where word.contains(where: \.isLetter) {
                guard !(word.count == 8 && ids.contains(word)), !found.contains(where: { $0.hasPrefix(word) || word.hasPrefix($0) }) else { continue }
                found.append(word)
            }
        }
        return found
    }

    // The paths of a note under a top folder of one of the roots (so a module name or a web address is not one) that
    // none of the roots has now.
    static func paths(in text: String, roots: [String]) -> [String] {
        let fm = FileManager.default
        func isFolder(_ path: String) -> Bool { var dir: ObjCBool = false; return fm.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue }
        var seen = Set<String>(), missing: [String] = []
        for var p in matches(path, text) {
            while let last = p.last, ".-/".contains(last) { p.removeLast() }
            let top = String(p.prefix { $0 != "/" })
            guard p.contains("/"), !p.split(separator: "/").contains(".."), top != ".", seen.insert(p).inserted,
                  roots.contains(where: { isFolder($0 + "/" + top) }) else { continue }
            if !roots.contains(where: { fm.fileExists(atPath: $0 + "/" + p) }) { missing.append(p) }
        }
        return missing
    }
}
