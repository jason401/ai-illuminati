import Foundation
import CryptoKit
import AILocalization
import AIRuntime
import AIWorkspace

// Paper projects (docs/PAPER_WORKFLOW.md): a Git project made from the bundled template (Resources/paper, a copy of
// tools/paper), and the app's own paper_check after an answer that changed the manuscript, results or citations.
// The check always runs the app's copy of paper_check.py: the paper folder's copy is the AI's to edit, and the app runs
// outside the AI's sandbox.
public enum PaperProject {
    static var source = WorkspaceInvocation.resources.appendingPathComponent("paper")   // tests: tools/paper
    // The IEEE citation style (CC BY-SA 3.0, citation-style-language/styles), fetched once per new paper; nil: skipped.
    static var cslURL: URL? = URL(string: "https://raw.githubusercontent.com/citation-style-language/styles/master/ieee.csl")
    static let maxFile = 50 << 20, maxTotal = 500 << 20   // what may go into the first commit of an existing folder
    // Files whose change makes the check run: numbers, citations, figures and the raw data list.
    static let watched = ["manuscript/", "results/", "figures/", "sources/citations.tsv", "data/MANIFEST.tsv"]
    // The paper scripts copied into a new paper's tools/ (build_app.sh bundles the same list).
    static let scripts = ["paper_check.py", "cite_evidence.py", "data_manifest.py", "ieee_reference.py", "bib_sync.py"]

    static func error(_ korean: String, _ english: String) -> NSError { ProjectError.make(L(korean, english)) }

    /// A folder made from the template: PAPER.md and a manuscript folder.
    public static func isPaper(_ root: String) -> Bool {
        let fm = FileManager.default
        var folder: ObjCBool = false
        return fm.fileExists(atPath: root + "/PAPER.md") && fm.fileExists(atPath: root + "/manuscript", isDirectory: &folder) && folder.boolValue
    }

    // Big files stay outside Git (data/MANIFEST.tsv records them): checked before anything is copied or committed.
    // Ignored names (template .gitignore: *.mat, *.h5, data/raw/ …) do not count.
    static func checkSizes(_ folder: String) throws {
        let ignored = [".mat", ".h5", ".hdf5", ".mph", ".tdms"]
        var total = 0
        let fm = FileManager.default
        // Relative paths from the enumerator itself: /var and /private/var name the same folder.
        guard let walk = fm.enumerator(atPath: folder) else { return }
        while let rel = walk.nextObject() as? String {
            let type = walk.fileAttributes?[.type] as? FileAttributeType
            if type == .typeDirectory, [".git", "data/raw", "build"].contains(rel) || (rel as NSString).lastPathComponent == "__pycache__" { walk.skipDescendants(); continue }
            guard type == .typeRegular, !ignored.contains(where: { rel.lowercased().hasSuffix($0) }) else { continue }
            let size = (walk.fileAttributes?[.size] as? NSNumber)?.intValue ?? 0
            if size > maxFile {
                throw error("\(rel)가 \(size >> 20) MB예요. 큰 원본 데이터는 data/raw/나 논문 폴더 밖으로 옮기고 data/MANIFEST.tsv에 적어 주세요.",
                            "\(rel) is \(size >> 20) MB. Move raw data to data/raw/ or outside the paper folder and list it in data/MANIFEST.tsv.")
            }
            total += size
        }
        if total > maxTotal {
            throw error("폴더가 너무 커요 (\(total >> 20) MB). 원본 데이터를 data/raw/나 폴더 밖으로 옮겨 주세요.",
                        "The folder is too big (\(total >> 20) MB). Move raw data to data/raw/ or outside the folder.")
        }
    }

    /// Copies what the folder lacks from the template (never overwrites), the paper scripts into tools/, and the IEEE style.
    /// Returns the files it added, relative to the folder.
    // An existing .gitignore keeps its lines; the template's raw-data rules it lacks are added under them, so the
    // first commit of an adopted folder leaves raw data out as the size check assumed.
    static func ignoreRawData(_ folder: String) throws {
        let url = URL(fileURLWithPath: folder).appendingPathComponent(".gitignore")
        guard let template = try? String(contentsOf: source.appendingPathComponent("template/.gitignore"), encoding: .utf8),
              let current = try? String(contentsOf: url, encoding: .utf8) else { return }
        let have = Set(current.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
        let missing = template.split(separator: "\n").map(String.init).filter { !$0.hasPrefix("#") && !$0.isEmpty && !have.contains($0) }
        guard !missing.isEmpty else { return }
        let block = (current.hasSuffix("\n") || current.isEmpty ? "" : "\n") + "# AI Illuminati paper template: raw data stays outside Git (data/MANIFEST.tsv)\n" + missing.joined(separator: "\n") + "\n"
        try (current + block).write(to: url, atomically: true, encoding: .utf8)
    }

    @discardableResult static func scaffold(_ folder: String) throws -> [String] {
        let fm = FileManager.default
        let template = source.appendingPathComponent("template")
        guard fm.fileExists(atPath: template.path) else {
            throw error("논문 템플릿을 찾지 못했어요 (앱 Resources/paper). 앱을 다시 빌드해 주세요.", "The paper template is missing (app Resources/paper). Rebuild the app.")
        }
        var added: [String] = []
        func copy(_ from: URL, _ rel: String) throws {
            let to = URL(fileURLWithPath: folder).appendingPathComponent(rel)
            var directory: ObjCBool = false
            guard fm.fileExists(atPath: from.path, isDirectory: &directory) else { return }
            if directory.boolValue {
                try fm.createDirectory(at: to, withIntermediateDirectories: true)
                for name in try fm.contentsOfDirectory(atPath: from.path) where name != ".DS_Store" {
                    try copy(from.appendingPathComponent(name), rel.isEmpty ? name : rel + "/" + name)
                }
            } else if (try? fm.attributesOfItem(atPath: to.path)) == nil {
                try fm.copyItem(at: from, to: to); added.append(rel)
            }
        }
        try copy(template, "")
        for script in scripts {
            try copy(source.appendingPathComponent(script), "tools/" + script)
        }
        let csl = URL(fileURLWithPath: folder).appendingPathComponent("manuscript/ieee.csl")
        if let cslURL, !fm.fileExists(atPath: csl.path) {
            // Without it pandoc uses its default style; the paper still builds.
            // Written here after the wait, never by the late callback: a file appearing after the first commit would be left out of it.
            var request = URLRequest(url: cslURL); request.timeoutInterval = 15
            let done = DispatchSemaphore(value: 0), lock = NSLock()
            var fetched: Data?
            let task = URLSession.shared.dataTask(with: request) { data, response, _ in
                if let data, (response as? HTTPURLResponse)?.statusCode == 200, data.count < 1 << 20, String(decoding: data.prefix(200), as: UTF8.self).contains("<?xml") {
                    lock.lock(); fetched = data; lock.unlock()
                }
                done.signal()
            }
            task.resume()
            if done.wait(timeout: .now() + 20) == .timedOut { task.cancel() }
            lock.lock(); let style = fetched; fetched = nil; lock.unlock()
            if let style, (try? style.write(to: csl, options: .withoutOverwriting)) != nil { added.append("manuscript/ieee.csl") }
        }
        return added
    }

    // MARK: the check after an answer

    public struct Check: Codable, Equatable {
        public internal(set) var errors = 0
        var warnings = 0
        // The open marks, shown under the answer and in project info (⑦); rejected = the author's [해석✗] not yet rewritten.
        public internal(set) var tbd = 0, interpretations = 0, refs = 0, unquoted = 0, rejected = 0
        public internal(set) var lines: [String] = []   // the errors, then the warnings, at most 40
        init() {}
        // Written by hand so a field added later reads as its default from older chats: a failed decode here would
        // fail the whole chat file (ChatTurn's Codable is synthesized), not only this turn's result line.
        enum CodingKeys: String, CodingKey { case errors, warnings, tbd, interpretations, refs, unquoted, rejected, lines }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func int(_ key: CodingKeys) -> Int { (try? c.decodeIfPresent(Int.self, forKey: key)) ?? 0 }
            errors = int(.errors); warnings = int(.warnings); tbd = int(.tbd)
            interpretations = int(.interpretations); refs = int(.refs); unquoted = int(.unquoted); rejected = int(.rejected)
            lines = (try? c.decodeIfPresent([String].self, forKey: .lines)) ?? []
        }
        public var summary: String {
            var parts = [L("오류 \(errors)", "\(errors) errors")]
            if tbd > 0 { parts.append("[TBD] \(tbd)") }
            if interpretations > 0 { parts.append(L("[해석] \(interpretations)", "[해석] \(interpretations)")) }
            if rejected > 0 { parts.append(L("거절된 [해석] \(rejected)", "\(rejected) rejected [해석]")) }
            if refs > 0 { parts.append("[ref?] \(refs)") }
            if unquoted > 0 { parts.append(L("근거 없는 인용 \(unquoted)", "\(unquoted) citations without a quote")) }
            return "paper_check: " + parts.joined(separator: " · ")
        }
    }

    // paper_check's text report ("ERROR where: msg" lines, then "paper_check: N errors, …") → counts. The text, not --json:
    // shorter, and a report cut at the output limit still counts what it kept. The open marks are warnings (errors with --strict).
    static func parse(_ text: String) -> Check? {
        var check = Check(), errors: [String] = [], warnings: [String] = [], total: (Int, Int)?
        for raw in text.split(separator: "\n") {
            let line = String(raw)
            if line.hasPrefix("paper_check: ") {
                let numbers = line.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                if numbers.count >= 2 { total = (numbers[0], numbers[1]) }
                continue
            }
            let level = line.prefix(5).trimmingCharacters(in: .whitespaces)
            guard ["ERROR", "WARN"].contains(level) else { continue }
            let rest = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            let msg = rest.range(of: ": ").map { String(rest[$0.upperBound...]) } ?? rest
            if msg.hasPrefix("open placeholder [TBD") { check.tbd += 1 }
            else if msg.hasPrefix("open placeholder [ref?") { check.refs += 1 }
            else if msg.hasPrefix("interpretation not yet approved") { check.interpretations += 1 }
            else if msg.contains("no supporting quote in sources/citations.tsv") { check.unquoted += 1 }
            else if msg.hasPrefix("interpretation rejected by the author") { check.rejected += 1 }
            if level == "ERROR" { errors.append(rest) } else { warnings.append(rest) }
        }
        guard total != nil || !errors.isEmpty || !warnings.isEmpty else { return nil }
        check.errors = max(total?.0 ?? 0, errors.count); check.warnings = max(total?.1 ?? 0, warnings.count)
        check.lines = Array((errors + warnings).prefix(40))
        return check
    }

    /// Whether the answer changed what the check reads: committed since `head` or not committed yet.
    public static func touched(root: String, since head: String?) -> Bool {
        var paths = (try? ProjectProcess.git(["ls-files", "--others", "--exclude-standard"], root: root)) ?? ""
        if let head { paths += "\n" + ((try? ProjectProcess.git(["diff", "--name-only", head], root: root)) ?? "") }
        else { paths += "\n" + ((try? ProjectProcess.git(["diff", "--name-only", "HEAD"], root: root)) ?? "") }
        return paths.split(separator: "\n").contains { line in watched.contains { line.hasPrefix($0) } }
    }

    public static func head(_ root: String) -> String? { try? ProjectProcess.git(["rev-parse", "--verify", "-q", "HEAD"], root: root) }

    /// The app's paper_check on the folder, offline (no --online, no --data hashing). nil: it could not run.
    public static func check(root: String, token: DebateCancellation? = nil) -> Check? {
        runCheck(root, [], token: token).flatMap(parse)
    }
    // -I: nothing from the paper folder or the user's site-packages is imported; cwd is not the paper folder.
    // --confined: links and absolute paths out of the folder are not read (the app reads more than the AI may).
    static func runCheck(_ root: String, _ options: [String], token: DebateCancellation?) -> String? {
        let script = source.appendingPathComponent("paper_check.py").path
        guard FileManager.default.fileExists(atPath: script) else { return nil }
        return (try? ProjectProcess.run("/usr/bin/python3", ["-I", "-B", script, "--confined"] + options + [root], cwd: NSTemporaryDirectory(),
                                        token: token, deadline: Date().addingTimeInterval(60)))?.output
    }

    /// What the AI gets when errors remain after its answer.
    public static func fixNote(_ check: Check) -> String {
        "\n[paper_check found \(check.errors) errors after your answer (the app ran its own copy, offline)]\n"
            + check.lines.prefix(30).joined(separator: "\n")
            + "\n[End of paper_check]\nFix these errors now in the paper project, run python3 -B tools/paper_check.py until it reports 0 errors, then commit."
            + " Do not report the work as done while errors remain; if one cannot be fixed without the author, say which and why."
    }

    // MARK: Stage 2 (chat folder PAPER_PLAN.md §10): PAPER.md in the answer (⑥), the paper's state (⑦), [해석] approvals (⑧)

    // PAPER.md as the app reads it: never through a link (the app may read more than the AI), at most 512 KB.
    static func paperText(_ root: String) -> String? {
        let url = URL(fileURLWithPath: root).appendingPathComponent("PAPER.md")
        guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]),
              values.isSymbolicLink != true, values.isRegularFile == true, (values.fileSize ?? 0) < 512 << 10 else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// PAPER.md's "## " sections in order, each with the text up to the next one.
    static func sections(_ text: String) -> [(title: String, body: String)] {
        var out: [(title: String, body: String)] = [], title: String?, body: [Substring] = []
        func close() { if let title { out.append((title, body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))) } }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("## ") { close(); title = line.dropFirst(3).trimmingCharacters(in: .whitespaces); body = [] }
            else if title != nil { body.append(line) }
        }
        close()
        return out
    }
    static let stageTitles = ["current stage", "현재 단계"], nextTitles = ["next steps", "next step", "다음 할 일", "다음 단계"]
    static func section(_ all: [(title: String, body: String)], _ titles: [String]) -> String? {
        all.first { s in titles.contains { s.title.lowercased().hasPrefix($0) } }.map(\.body).flatMap { $0.isEmpty ? nil : $0 }
    }
    // The "Status:" paragraph under the title (DRAFT v0, approved v1 …).
    static func statusLine(_ text: String) -> String? {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)[...]
        guard let start = lines.firstIndex(where: { $0.hasPrefix("Status:") }) else { return nil }
        lines = lines[start...]
        let paragraph = lines.prefix { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("#") }
        return paragraph.joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
    static func cut(_ text: String, _ most: Int) -> String { text.count <= most ? text : String(text.prefix(most)) + " …" }

    /// Where a paper project's answer starts (⑥): PAPER.md's status, current stage and next steps. nil: not a paper, or none written.
    public static func brief(_ root: String) -> String? {
        guard isPaper(root), let text = paperText(root) else { return nil }
        let all = sections(text)
        var parts: [String] = []
        if let status = statusLine(text) { parts.append(cut(status, 400)) }
        if let stage = section(all, stageTitles) { parts.append("Current stage:\n" + cut(stage, 700)) }
        if let next = section(all, nextTitles) { parts.append("Next steps:\n" + cut(next, 1200)) }
        guard !parts.isEmpty else { return nil }
        return "\n[Paper state from PAPER.md, read by the app when this answer started; the whole file is in the project]\n" + parts.joined(separator: "\n")
            + "\n[End of paper state] Go on from it unless the user asks for something else. When a step is done or the stage changes,"
            + " update Current stage and Next steps in PAPER.md in the same commit."
    }

    /// One row of PAPER.md's Claims or Figures table (⑦).
    public struct Row: Identifiable, Equatable {
        public let id: String, text: String, evidence: String, status: String
    }
    /// What project info shows of a paper (⑦).
    public struct Status: Equatable {
        public internal(set) var stage: String?
        public internal(set) var next: [String] = []
        public internal(set) var claims: [Row] = [], figures: [Row] = []
        public internal(set) var check: Check?
        public internal(set) var pending: [Interpretation] = []
        init() {}
    }
    // A Markdown table in a section: columns found by their header names (first match), rows without the main cell skipped.
    static func rows(_ body: String?, id: [String], text: [String], evidence: [String], status: [String]) -> [Row] {
        let lines = (body ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("|") }
        func cells(_ line: String) -> [String] {
            var parts = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.first == "" { parts.removeFirst() }
            if parts.last == "" { parts.removeLast() }
            return parts
        }
        guard let header = lines.first.map(cells) else { return [] }
        func column(_ names: [String]) -> Int? { header.firstIndex { h in names.contains { h.lowercased().hasPrefix($0) } } }
        let ci = column(id), ct = column(text), ce = column(evidence), cs = column(status)
        return lines.dropFirst().map(cells).filter { !$0.allSatisfy { $0.allSatisfy { "-: ".contains($0) } } }.compactMap { row in
            func at(_ i: Int?) -> String { i.flatMap { $0 < row.count ? row[$0] : nil } ?? "" }
            guard !at(ct).isEmpty else { return nil }
            return Row(id: at(ci), text: at(ct), evidence: at(ce), status: at(cs))
        }
    }
    /// The paper's state for project info: PAPER.md's stage, next steps, claims and figures, the app's paper_check and the
    /// open [해석] sentences. Runs paper_check twice (up to a minute each): call it off the main thread.
    public static func status(_ root: String, token: DebateCancellation? = nil) -> Status {
        var status = Status()
        if let text = paperText(root) {
            let all = sections(text)
            status.stage = section(all, stageTitles) ?? statusLine(text)
            status.next = (section(all, nextTitles) ?? "").split(separator: "\n").map { line -> String in
                var item = line.trimmingCharacters(in: .whitespaces)
                if let marker = item.range(of: #"^(?:[-*•]|\d+[.)])\s+"#, options: .regularExpression) { item.removeSubrange(marker) }
                return item
            }.filter { !$0.isEmpty }.prefix(8).map { $0 }
            status.claims = rows(section(all, ["claims"]), id: ["id"], text: ["claim"], evidence: ["evidence"], status: ["status"])
            status.figures = rows(section(all, ["figures"]), id: ["fig"], text: ["shows"], evidence: ["made by"], status: ["data status", "status"])
        }
        status.check = check(root: root, token: token)
        status.pending = interpretations(root, token: token) ?? []
        return status
    }

    /// One open [해석] sentence for the author's card (⑧): where it is, the sentence as written and as read.
    public struct Interpretation: Identifiable, Equatable, Decodable {
        public internal(set) var root = ""
        public let file: String, line: Int, index: Int   // index: which mark of the line
        let sentence: String                              // as in the file, for the change
        public let shown: String                          // [[shown|id]] as shown
        enum CodingKeys: String, CodingKey { case file, line, index, sentence, shown }
        // The same sentence keeps its id while lines move above it.
        public var id: UUID {
            var bytes = Array(SHA256.hash(data: Data((root + "\u{0}" + file + "\u{0}" + sentence).utf8)).prefix(16))
            bytes[6] = (bytes[6] & 0x0F) | 0x50; bytes[8] = (bytes[8] & 0x3F) | 0x80
            return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        }
    }
    /// The open [해석] sentences, by the app's paper_check (prose only: not comments, code or math). nil: it could not run.
    public static func interpretations(_ root: String, token: DebateCancellation? = nil) -> [Interpretation]? {
        guard isPaper(root), let output = runCheck(root, ["--interpretations"], token: token),
              var found = try? JSONDecoder().decode([Interpretation].self, from: Data(output.utf8)) else { return nil }
        for i in found.indices { found[i].root = root }
        return found
    }

    // The file's real path is in the folder's real path (no link anywhere on the way leads out).
    static func inside(_ url: URL, _ root: String) -> Bool {
        let real = URL(fileURLWithPath: root).resolvingSymlinksInPath().standardizedFileURL.path
        return url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(real + "/")
    }

    /// Whether a manuscript file has a sentence the author rejected ([해석✗]) and the AI has not rewritten yet: the next
    /// answer gets paper_check's errors even when the last check had none (the card's own commit starts the next turn).
    public static func hasRejected(_ root: String) -> Bool {
        let folder = URL(fileURLWithPath: root).appendingPathComponent("manuscript")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".md") }.contains { name in
            let url = folder.appendingPathComponent(name)
            guard inside(url, root), ((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) < 8 << 20,
                  let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
            return text.contains("[해석✗]") || text.contains("[interp✗]")
        }
    }

    public enum Decision: Equatable { case done(committed: Bool), changed }
    /// The author's Approve ([해석] → [해석✓]) or Reject ([해석✗], which paper_check reports as an error until the sentence is
    /// rewritten or removed) on one sentence. Only the mark changes, and only when the sentence is still there as listed;
    /// committed alone when the file had no other change (else left for the next answer's commit). Never pushed here.
    public static func decide(_ item: Interpretation, approve: Bool) throws -> Decision {
        let root = item.root
        guard isPaper(root), !item.file.contains(".."), item.file.hasPrefix("manuscript/"), item.file.hasSuffix(".md") else { return .changed }
        let url = URL(fileURLWithPath: root).appendingPathComponent(item.file)
        // Checked again now: manuscript/ or the file may have become a link out of the folder since the listing.
        guard inside(url, root), let text = try? String(contentsOf: url, encoding: .utf8) else { return .changed }
        var lines = text.components(separatedBy: "\n")
        // The listed line first; else the one line anywhere that still has the sentence and its mark ([해석] or [interp]).
        func spot(_ line: String) -> Range<String.Index>? {
            var from = line.startIndex
            while let found = line.range(of: #"\[(?:해석|interp)\]"#, options: .regularExpression, range: from..<line.endIndex) {
                let before = line[..<found.lowerBound]
                if before.trimmingCharacters(in: .whitespaces).hasSuffix(item.sentence) { return found }
                from = found.upperBound
            }
            return nil
        }
        var at: (Int, Range<String.Index>)?
        if item.line >= 1, item.line <= lines.count, let range = spot(lines[item.line - 1]) { at = (item.line - 1, range) }
        else {
            let hits = lines.indices.compactMap { i in spot(lines[i]).map { (i, $0) } }
            if hits.count == 1 { at = hits[0] }
        }
        guard let (index, range) = at else { return .changed }
        let clean = (try? ProjectProcess.git(["status", "--porcelain", "--", item.file], root: root))?.isEmpty == true
        let word = lines[index][range].dropFirst().dropLast()
        lines[index].replaceSubrange(range, with: "[" + word + (approve ? "✓]" : "✗]"))
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        guard clean else { return .done(committed: false) }
        let message = (approve ? "Author approves interpretation (" : "Author rejects interpretation (") + item.file + ":\(index + 1))"
        let committed = (try? ProjectProcess.git(["commit", "-q", "-m", message, "--", item.file], root: root)) != nil
        return .done(committed: committed)
    }
}
