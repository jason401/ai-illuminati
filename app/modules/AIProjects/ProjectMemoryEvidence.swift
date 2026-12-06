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

    // Open progress notes (memory plan 4-2) unchanged for `staleDays` with no commit in that time on what they name: a
    // commit they cite, a changed file they name with its extension (a path, or a bare file name), or a subject sharing two
    // rare words with them (`rare`). Only a sign for the cleanup meeting: finished work becomes a log note, stopped or unclear
    // work stays. `changed`: the user's last edit, restore or Undo of a note (an AI's change replaces the note, so a new
    // createdAt). No roots: the age alone; a root Git cannot read is left out, and when none can be read nothing is marked.
    public static let staleDays = 14
    public static func stale(_ notes: [ProjectMemoryNote], changed: [UUID: Date] = [:], roots: [String], now: Date = Date(),
                             token: DebateCancellation? = nil) -> Set<UUID> {
        let since = now.addingTimeInterval(-Double(staleDays) * 86_400)
        let old = notes.filter { $0.state == .active && $0.kind == .progress && max($0.createdAt, changed[$0.id] ?? .distantPast) < since }
        guard !old.isEmpty else { return [] }
        var log: [(hash: String, words: Set<String>, files: [String])] = [], read = roots.isEmpty
        let start = ISO8601DateFormatter().string(from: since)
        for root in roots {
            guard token?.isCancelled != true else { return [] }
            // The last 200 subjects say which words are everyday words in this repository; the commits since `since` are the evidence.
            guard let recent = try? ProjectProcess.gitReply(["log", "--no-show-signature", "-n", "200", "--format=%s"], root: root, token: token, timeout: 10),
                  recent.status == 0,
                  let reply = try? ProjectProcess.gitReply(["log", "--no-show-signature", "--since=\(start)", "--format=%x1e%H%x09%s", "--name-only"],
                                                           root: root, token: token, timeout: 10), reply.status == 0 else { continue }
            read = true
            let frequent = frequentWords(recent.output.split(separator: "\n").map(String.init))
            for entry in reply.output.split(separator: "\u{1e}") {
                let lines = entry.split(separator: "\n").map(String.init)
                guard let head = lines.first?.split(separator: "\t", maxSplits: 1), let hash = head.first else { continue }
                log.append((hash.lowercased(), topicWords(head.count > 1 ? String(head[1]) : "").subtracting(frequent),
                            lines.dropFirst().map { $0.lowercased() }))
            }
        }
        guard read, token?.isCancelled != true else { return [] }
        let ids = Set(notes.map { String($0.id.uuidString.prefix(8)).lowercased() })
        return Set(old.filter { note in
            let cited = commits(in: note, ids: ids), words = topicWords(note.text), named = files(in: note.text)
            return !log.contains { c in
                cited.contains { c.hash.hasPrefix($0) || $0.hasPrefix(c.hash) }
                    || c.files.contains { file in
                        named.paths.contains { file == $0 || file.hasSuffix("/" + $0) } || named.names.contains((file as NSString).lastPathComponent)
                    }
                    || c.words.intersection(words).count >= 2
            }
        }.map(\.id))
    }

    // Whether a text (a saved fact, AIChat's knowledge review) and a project note name the same work (memory review P2):
    // a commit both cite, or two rare words shared, as `stale` judges a commit subject; here the everyday words are those
    // of the project's own notes. Built once per project for all its notes.
    public struct SameWork {
        let ids: Set<String>, everyday: Set<String>
        public init(_ notes: [ProjectMemoryNote]) {
            ids = Set(notes.map { String($0.id.uuidString.prefix(8)).lowercased() })
            everyday = frequentWords(notes.filter { $0.state != .deleted }.map(\.text))
        }
        public func matches(_ text: String, _ note: ProjectMemoryNote) -> Bool {
            let cited = commits(in: ProjectMemoryNote(kind: .decision, text: text), ids: ids)
            if commits(in: note, ids: ids).contains(where: { c in cited.contains { c.hasPrefix($0) || $0.hasPrefix(c) } }) { return true }
            return topicWords(text).subtracting(everyday).intersection(topicWords(note.text)).count >= 2
        }
    }

    // The files a note names with their extension, lowercased: paths (app/x.swift, AIChat/Memory.swift) and bare names
    // (Memory.swift). A folder or a name without extension is none: "Memory" or "Skills" alone names no file.
    static func files(in text: String) -> (paths: Set<String>, names: Set<String>) {
        var paths = Set<String>(), names = Set<String>()
        for var p in matches(path, text) {
            while let last = p.last, ".-/".contains(last) { p.removeLast() }
            while p.hasPrefix("./") { p.removeFirst(2) }   // git names files from the top: "./tools/x.sh" is "tools/x.sh"
            if p.contains("/"), hasExtension(p) { paths.insert(p.lowercased()) }
        }
        for n in matches(fileName, text) where hasExtension(n) { names.insert(n.lowercased()) }
        return (paths, names)
    }
    private static func hasExtension(_ p: String) -> Bool {
        let ext = (p as NSString).pathExtension, stem = ((p as NSString).lastPathComponent as NSString).deletingPathExtension
        return !ext.isEmpty && !stem.isEmpty && ext.first?.isLetter == true && ext.count <= 10
    }

    // What a commit subject and a note can share: ASCII words of four letters or more and Korean words of two syllables
    // or more (a trailing particle off), the usual ones aside.
    private static let common: Set<String> = ["with", "from", "that", "this", "when", "into", "only", "than", "then", "them",
                                              "also", "each", "more", "have", "make", "show", "keep", "after", "before", "where"]
    private static let particles = ["에서", "으로", "은", "는", "이", "가", "을", "를", "에", "의", "로", "도", "만", "와", "과"]
    static func topicWords(_ text: String) -> Set<String> {
        func hangul(_ c: Character) -> Bool { c.unicodeScalars.allSatisfy { (0xAC00...0xD7A3).contains($0.value) } }
        var found = Set<String>()
        // Composed first: Korean pasted from a file name or a path comes decomposed (NFD).
        for word in text.precomposedStringWithCanonicalMapping.lowercased().split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) && !hangul($0) }) {
            // A run of ASCII and Korean together ("Memory를") is two words.
            var parts: [String] = [], part = "", korean = false
            for c in word {
                if !part.isEmpty && hangul(c) != korean { parts.append(part); part = "" }
                part.append(c); korean = hangul(c)
            }
            parts.append(part)
            for var p in parts {
                if p.first.map(hangul) == true {
                    if let end = particles.first(where: { p.hasSuffix($0) && p.count - $0.count >= 2 }) { p.removeLast(end.count) }
                    if p.count >= 2 { found.insert(p) }
                } else if p.count >= 4 && p.contains(where: \.isLetter) && !common.contains(p) { found.insert(p) }
            }
        }
        return found
    }

    // The everyday words of a repository's subjects: in 20 subjects or more, or among the top tenth of its words by the
    // number of subjects they are in (ties across the cut left out, so never more than a tenth) and in 3 or more: two
    // commits on a note's topic do not make its words everyday.
    static func frequentWords(_ subjects: [String]) -> Set<String> {
        var count: [String: Int] = [:]
        for s in subjects { for w in topicWords(s) { count[w, default: 0] += 1 } }
        let ranked = count.values.sorted(by: >)
        guard !ranked.isEmpty else { return [] }
        let top = Int((Double(ranked.count) * 0.1).rounded(.up)), below = top < ranked.count ? ranked[top] : 0
        return Set(count.filter { $0.value >= 20 || ($0.value > below && $0.value >= 3) }.keys)
    }

    private static let bracket = try! NSRegularExpression(pattern: #"\[([^\[\]\n]*)\]"#)
    // Not part of a longer word, a #color or a 0x number; UUIDs are taken out first.
    private static let hex = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9#])[0-9A-Fa-f]{7,40}(?![A-Za-z0-9])"#)
    private static let uuid = try! NSRegularExpression(pattern: #"[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}"#)
    private static let fileName = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_./~@:+-])[A-Za-z0-9_-][A-Za-z0-9_.-]*\.[A-Za-z][A-Za-z0-9]{0,9}(?![A-Za-z0-9_/-]|\.[A-Za-z0-9_/-])"#)
    // A relative path of two parts or more, ASCII-bounded so Korean around it is fine; a glob or <placeholder> is none.
    private static let path = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_./~@:+-])[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.@+-]+)+/?(?![A-Za-z0-9_./*?<>{}\[@+-])"#)

    private static func matches(_ re: NSRegularExpression, _ text: String, group: Int = 0) -> [String] {
        re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range(at: group), in: text).map { String(text[$0]) } }
    }

    // The commits a note cites: an automatic log's full hashes, and hex words of 7–40 characters in [brackets] with a
    // letter and a digit (not a number, a date or a word like "defaced") that are not a UUID, a #color, a 0x number or
    // another note's 8-character id.
    static func commits(in note: ProjectMemoryNote, ids: Set<String>) -> [String] {
        var found = (note.commits ?? []).map { $0.lowercased() }
        for bracketed in matches(bracket, note.text, group: 1) {
            let inside = uuid.stringByReplacingMatches(in: bracketed, range: NSRange(bracketed.startIndex..., in: bracketed), withTemplate: " ")
            for word in matches(hex, inside).map({ $0.lowercased() }) where word.contains(where: \.isLetter) && word.contains(where: \.isNumber) {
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
