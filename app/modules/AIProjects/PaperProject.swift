import Foundation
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
        for script in ["paper_check.py", "cite_evidence.py", "data_manifest.py"] {
            try copy(source.appendingPathComponent(script), "tools/" + script)
        }
        let csl = URL(fileURLWithPath: folder).appendingPathComponent("manuscript/ieee.csl")
        if let cslURL, !fm.fileExists(atPath: csl.path) {
            // Without it pandoc uses its default style; the paper still builds.
            var request = URLRequest(url: cslURL); request.timeoutInterval = 15
            let done = DispatchSemaphore(value: 0)
            URLSession.shared.dataTask(with: request) { data, response, _ in
                if let data, (response as? HTTPURLResponse)?.statusCode == 200, data.count < 1 << 20, String(decoding: data.prefix(200), as: UTF8.self).contains("<?xml") {
                    if (try? data.write(to: csl, options: .withoutOverwriting)) != nil { added.append("manuscript/ieee.csl") }
                }
                done.signal()
            }.resume()
            _ = done.wait(timeout: .now() + 20)
        }
        return added
    }

    // MARK: the check after an answer

    public struct Check: Codable, Equatable {
        public internal(set) var errors = 0
        var warnings = 0, tbd = 0, interpretations = 0, refs = 0, unquoted = 0
        public internal(set) var lines: [String] = []   // the errors, then the warnings, at most 40
        init() {}
        // Written by hand so a field added later reads as its default from older chats: a failed decode here would
        // fail the whole chat file (ChatTurn's Codable is synthesized), not only this turn's result line.
        enum CodingKeys: String, CodingKey { case errors, warnings, tbd, interpretations, refs, unquoted, lines }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func int(_ key: CodingKeys) -> Int { (try? c.decodeIfPresent(Int.self, forKey: key)) ?? 0 }
            errors = int(.errors); warnings = int(.warnings); tbd = int(.tbd)
            interpretations = int(.interpretations); refs = int(.refs); unquoted = int(.unquoted)
            lines = (try? c.decodeIfPresent([String].self, forKey: .lines)) ?? []
        }
        public var summary: String {
            var parts = [L("오류 \(errors)", "\(errors) errors")]
            if tbd > 0 { parts.append("[TBD] \(tbd)") }
            if interpretations > 0 { parts.append(L("[해석] \(interpretations)", "[해석] \(interpretations)")) }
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
        let script = source.appendingPathComponent("paper_check.py").path
        guard FileManager.default.fileExists(atPath: script) else { return nil }
        // -I: nothing from the paper folder or the user's site-packages is imported; cwd is not the paper folder.
        // --confined: links and absolute paths out of the folder are not read (the app reads more than the AI may).
        guard let reply = try? ProjectProcess.run("/usr/bin/python3", ["-I", "-B", script, "--confined", root], cwd: NSTemporaryDirectory(),
                                                  token: token, deadline: Date().addingTimeInterval(60)) else { return nil }
        return parse(reply.output)
    }

    /// What the AI gets when errors remain after its answer.
    public static func fixNote(_ check: Check) -> String {
        "\n[paper_check found \(check.errors) errors after your answer (the app ran its own copy, offline)]\n"
            + check.lines.prefix(30).joined(separator: "\n")
            + "\n[End of paper_check]\nFix these errors now in the paper project, run python3 -B tools/paper_check.py until it reports 0 errors, then commit."
            + " Do not report the work as done while errors remain; if one cannot be fixed without the author, say which and why."
    }
}
