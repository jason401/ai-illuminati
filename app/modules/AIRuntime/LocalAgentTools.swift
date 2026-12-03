import Foundation

// Stage 2 of docs/LOCAL_AGENT_PLAN.md: the tools a local model sees carry Hermes Agent's names, arguments and result
// shapes (read_file, search_files, patch, write_file), which Qwen's hermes-adapted models were trained on. Each one
// is run by the app's file bridge (workspace_mcp.py's list_files, search_files, read_document, edit_file, write_file),
// given here as `bridge`, so the folder rules and backups stay where they are and workspace_mcp.py is not changed.
// The names, the schema wording and the brief are adapted from Hermes Agent (MIT, © 2025 Nous Research).
extension LocalAgent {
    // One call of the app's file bridge by its own tool name; the result is the bridge's text and its error flag.
    public typealias Bridge = (_ name: String, _ arguments: [String: Any]) -> Output

    // `checks`: the bridge also offers check_syntax, run after each edit that went through (stage 8).
    public static func hermesTools(folder: String, checks: Bool = false, bridge: @escaping Bridge) -> [Tool] {
        // The bridge gives real paths (/private/var/…); the caller's folder may be the short form of the same one.
        let real = folder.withCString { realpath($0, nil) }.map { path in defer { free(path) }; return String(cString: path) }
        let trim = { (path: String) in path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path }
        let files = HermesFiles(folders: Array(Set([folder, real ?? folder])).map(trim), base: trim(folder), bridge: bridge, memory: HermesFiles.Memory(), checks: checks)
        let string: [String: Any] = ["type": "string"], integer: [String: Any] = ["type": "integer"]
        func schema(_ properties: [String: [String: Any]], _ required: [String]) -> [String: Any] {
            ["type": "object", "properties": properties, "required": required]
        }
        func with(_ base: [String: Any], _ description: String) -> [String: Any] { base.merging(["description": description]) { $1 } }
        return [
            Tool(name: "read_file", description: "Read a text file with line numbers and pagination, or list a directory. Output format: 'LINE_NUM|CONTENT'. Reads exceeding ~100K characters are truncated on a line boundary and return a next_offset; continue with offset to read the rest.",
                 parameters: schema(["path": with(string, "File to read, or a directory to list (relative to the working folder, or absolute)"),
                                     "offset": with(integer, "Line number to start reading from (1-indexed); negative reads the last N lines"),
                                     "limit": with(integer, "Maximum number of lines to read (default and maximum 2000)")], ["path"]),
                 aliases: ["read", "read_document", "view", "cat", "open_file"], run: files.read),
            Tool(name: "search_files", description: "Search file contents or find files by name. Content search returns one 'path:line:text' per match.",
                 parameters: schema(["pattern": with(string, "Regex for content search; glob (e.g. '*.py', '*config*') for file search."),
                                     "target": ["type": "string", "enum": ["content", "files"], "description": "'content' searches inside files, 'files' finds files by name."],
                                     "path": with(string, "Directory or file to search in (default: the working folder)."),
                                     "file_glob": with(string, "Content search only: filter files by pattern (e.g. '*.py')."),
                                     "limit": with(integer, "Maximum number of results (default 50)."),
                                     "offset": with(integer, "Skip first N results for pagination."),
                                     "output_mode": ["type": "string", "enum": ["content", "files_only", "count"], "description": "Content search only: 'content' shows matching lines with line numbers, 'files_only' lists file paths, 'count' shows match counts per file."]], ["pattern"]),
                 aliases: ["search", "grep", "find", "find_files", "list_files", "glob"], run: files.search),
            Tool(name: "patch", description: "Targeted find-and-replace edits in files. Finds a unique string and replaces it. Returns a unified diff.",
                 parameters: schema(["path": with(string, "File path to edit."),
                                     "old_string": with(string, "Exact text to find and replace. Must be unique in the file unless replace_all=true. Include surrounding context lines to ensure uniqueness."),
                                     "new_string": with(string, "Changed replacement text; it must differ from old_string. Pass empty string '' to delete the matched text."),
                                     "replace_all": ["type": "boolean", "description": "Replace all occurrences instead of requiring a unique match"]], ["path", "old_string", "new_string"]),
                 aliases: ["edit", "edit_file", "str_replace", "replace", "apply_patch", "replace_in_file"], run: files.patch),
            Tool(name: "write_file", description: "Write content to a file, completely replacing existing content. Creates parent directories automatically. OVERWRITES the entire file — use 'patch' for targeted edits.",
                 parameters: schema(["path": with(string, "Path to the file to write (will be created if it doesn't exist, overwritten if it does)"),
                                     "content": with(string, "Complete content to write to the file")], ["path", "content"]),
                 aliases: ["write", "create_file", "save_file"], run: files.write),
        ]
    }

    // The short brief (stage 1's words with Hermes's tool names), which the app's hands use: on the benchmark it did
    // better than Hermes's long brief with the same tools (stage 7: 8/9 against 7/9, task 07 3/4 against 0/9; the long
    // brief's "match the existing style, touch only what is needed" kept a `let` that had to become a computed `var`).
    public static func shortBrief(folder: String, check: String?) -> String {
        "You are a coding agent working in the folder \(folder). Use the tools to read, search and change files there; "
            + "paths may be relative to that folder. Read a file before you change it, and change files only with the tools "
            + "(patch for a small change, write_file for a whole file). "
            + (check == nil ? "" : "Use run_check to check your work and fix what fails. ")
            + "Do not change tests unless asked. When the task is done, answer with a short report of what you changed."
    }

    // The system prompt for coding with the Hermes tools: Hermes's coding brief without its terminal, todo and Git
    // parts (there is no shell here; `check` is the one command run_check runs), and its tool-use enforcement block,
    // which Hermes gives qwen and similar models only and we always give.
    public static func codingBrief(folder: String, check: String?) -> String {
        let verify = check.map {
            "- Use `run_check` to run the task's check (`\($0)`) and confirm it passes before claiming the work is done. It is the only command you can run; there is no terminal."
        } ?? "- There is no terminal: you cannot run commands. Check your change by reading the code again."
        return """
        You are a coding agent working inside the folder \(folder). Operate like a careful senior engineer. \
        Paths may be relative to that folder.

        Gather context first:
        - Read the relevant files with `read_file` and locate code with `search_files` before changing anything. \
        Trace a symbol to its definition and usages rather than guessing its shape.
        - Batch independent lookups: when several reads/searches don't depend on each other, issue them together in one turn.
        - Never invent files, symbols, APIs, or imports. If you haven't seen it in the folder, go look.

        Make changes through the tools, not the chat:
        - Edit with `patch`/`write_file`. Do NOT print code blocks as a substitute for editing — apply the change, then summarise it.
        - Edit format: author new files with `write_file`; for edits to existing code use `patch` with `old_string`/`new_string` — \
        match a unique snippet and swap it.
        - Match the project's existing style and conventions. Touch only what the task needs — no drive-by refactors, renames, \
        or reformatting — and add any imports your code requires. Do not change tests unless the task asks for it.
        - If an edit fails to apply, re-read the file to get the current exact contents before retrying — don't repeat a stale \
        patch. If the same region fails twice, rewrite the enclosing function or file with `write_file` instead of attempting \
        a third patch.

        Verify, and know when to stop:
        \(verify)
        - Fix root causes, not symptoms: when you find a bug, check sibling call paths for the same flaw.
        - Be concise: when the task is done, answer with a short report of what you changed.

        # Tool-use enforcement
        You MUST use your tools to take action — do not describe what you would do or plan to do without actually doing it. \
        When you say you will perform an action (e.g. 'I will run the tests', 'Let me check the file'), you MUST immediately \
        make the corresponding tool call in the same response. Never end your turn with a promise of future action — execute it now.
        Keep working until the task is actually complete. Do not stop with a summary of what you plan to do next time.
        Every response should either (a) contain tool calls that make progress, or (b) deliver a final result to the user. \
        Responses that only describe intentions without acting are not acceptable.
        """
    }
}

// The Hermes tools over the bridge. Paths in results are relative to the folder: shorter, and a small model then
// does not copy (and break) long absolute paths. Unlike Hermes, a result that holds code (a read, search lines, a
// diff) is plain text, not JSON: in JSON Swift's "\(name)" shows as "\\(name)", and on the benchmark's task 07 the
// 9B model copied that doubled backslash into its edits (stage 2's first run; Hermes's first 07 failure was the same).
struct HermesFiles {
    let folders: [String]
    let base: String                   // relative paths are made absolute in it: the app's bridge would take its first root (the chat's folder)
    let bridge: LocalAgent.Bridge
    let memory: Memory
    var checks = false
    static let readLines = 2000, readCharacters = 100_000, diffCharacters = 6000
    final class Memory {
        var failedPatches: [String: Int] = [:]   // patches that missed, per file, since its last good one
        var applied: Set<String> = []            // file + new_string of patches that went through ("already applied")
        var seen: Set<String> = []               // files read, patched or written in this run (stage 8: write_file's guard)
    }

    func read(_ arguments: [String: Any]) -> LocalAgent.Output {
        let arguments = Self.named(arguments)
        guard let path = arguments["path"] as? String, !path.isEmpty else { return Self.error("read_file: 'path' is required.") }
        let limit = min(max(Self.number(arguments["limit"]) ?? Self.readLines, 1), Self.readLines)
        var start = Self.number(arguments["offset"]) ?? 1
        if start < 0 {
            switch lines(path, from: 1, to: 1) {
            case .failed(let output): return output
            case .read(let probe): start = max(1, (probe["total_lines"] as? Int ?? 0) + start + 1)
            }
        }
        start = max(start, 1)
        switch lines(path, from: start, to: start + limit - 1) {
        case .failed(let output): return output
        case .read(let result):
            guard let total = result["total_lines"] as? Int else {   // a PDF or Office file: its text as the bridge gave it
                return LocalAgent.Output(result["text"] as? String ?? "")
            }
            if total > 0 && start > total { return Self.error("read_file: offset \(start) is past the end of \(relative(path)) (\(total) lines).") }
            // The rows the range holds (an empty last row is a line too, so count them from the label's range).
            let count = max(0, min(total, start + limit - 1) - start + 1)
            let rows = count == 0 ? [] : Self.body(result["text"] as? String ?? "").split(separator: "\n", omittingEmptySubsequences: false).prefix(count)
            var numbered = "", line = start, cut = false
            for row in rows {
                let next = "\(line)|\(row)\n"
                if numbered.count + next.count > Self.readCharacters && !numbered.isEmpty { cut = true; break }
                numbered += next; line += 1
            }
            memory.seen.insert(fixed(path))
            if total == 0 { return LocalAgent.Output("[\(relative(path)) is empty]") }
            var text = String(numbered.dropLast())
            if cut || line <= total { text += "\n[lines \(start)-\(line - 1) of \(total). Use offset=\(line) to read more.]" }
            return LocalAgent.Output(text)
        }
    }

    func search(_ arguments: [String: Any]) -> LocalAgent.Output {
        let arguments = Self.named(arguments)
        guard let pattern = arguments["pattern"] as? String, !pattern.isEmpty else { return Self.error("search_files: 'pattern' is required.") }
        let path = fixed(arguments["path"] as? String ?? "")
        let limit = max(Self.number(arguments["limit"]) ?? 50, 1), offset = max(Self.number(arguments["offset"]) ?? 0, 0)
        let target = (arguments["target"] as? String ?? "content").lowercased()
        if ["files", "find", "name", "filename"].contains(target) {
            // A name as the model sends it: with a folder, regex-escaped ("Banner\.swift") or in another case (benchmark 07).
            let name = (pattern.split(separator: "/").last.map(String.init) ?? pattern).replacingOccurrences(of: "\\", with: "")
            let glob = name.contains(where: { "*?[".contains($0) }) ? name : "*\(name)*"
            let loose = glob.contains("[") ? glob : glob.map { $0.isLetter && $0.isCased ? "[\($0.lowercased())\($0.uppercased())]" : String($0) }.joined()
            let listed = call("list_files", ["path": path, "pattern": loose])
            guard !listed.failed, let items = Self.decode(listed.text) as? [[String: Any]] else { return failure(listed, path) }
            let found = items.compactMap { $0["path"] as? String }.map(relative)
            if found.isEmpty { return LocalAgent.Output("[no files match \(glob)]") }
            var text = found.dropFirst(offset).prefix(limit).joined(separator: "\n")
            if found.count > offset + limit { text += "\n[\(found.count) files in all. Use offset=\(offset + limit) for more.]" }
            return LocalAgent.Output(text)
        }
        var request: [String: Any] = ["query": pattern, "path": path, "max_results": min(offset + limit, 1000)]
        // The bridge matches a glob against the file name only.
        if let glob = (arguments["file_glob"] as? String)?.split(separator: "/").last, !glob.isEmpty { request["pattern"] = String(glob) }
        let searched = call("search_files", request)
        guard !searched.failed, let result = Self.decode(searched.text) as? [String: Any] else { return failure(searched, path) }
        let matches = Array((result["matches"] as? [[String: Any]] ?? []).dropFirst(offset))
        if matches.isEmpty { return LocalAgent.Output("[no matches. Try a simpler pattern, another path, or target='files' to find files by name]") }
        // Grep's shapes: path:line:text, a file per line, or path:count.
        var files: [String] = [], counts: [String: Int] = [:]
        for match in matches {
            let file = relative(match["path"] as? String ?? "")
            if counts[file] == nil { files.append(file) }
            counts[file, default: 0] += 1
        }
        var text: String
        switch arguments["output_mode"] as? String ?? "content" {
        case "files_only": text = files.joined(separator: "\n")
        case "count": text = files.map { "\($0):\(counts[$0] ?? 0)" }.joined(separator: "\n")
        default: text = matches.map { "\(relative($0["path"] as? String ?? "")):\($0["line"] as? Int ?? 0):\($0["text"] as? String ?? "")" }.joined(separator: "\n")
        }
        if result["truncated"] as? Bool == true { text += "\n[more matches not shown. Use offset=\(offset + matches.count) or a narrower pattern.]" }
        return LocalAgent.Output(text)
    }

    func patch(_ arguments: [String: Any]) -> LocalAgent.Output {
        let arguments = Self.named(arguments)
        guard let path = arguments["path"] as? String, !path.isEmpty else { return Self.error("patch: 'path' is required.") }
        guard let old = arguments["old_string"] as? String, let new = arguments["new_string"] as? String else {
            return Self.error("patch: 'old_string' and 'new_string' are required strings. Re-emit the call with both set.")
        }
        if old.isEmpty { return Self.error("patch: old_string is empty. Give the exact text to replace, or use write_file for a new file.") }
        if old == new { return Self.error("patch: new_string must differ from old_string.") }
        let all = Self.flag(arguments["replace_all"])
        // The whole file before, for the diff and the loose match (none for a file longer than one read).
        let before: String?
        switch lines(path, from: 1, to: 100_000_000) {
        case .failed(let output): return output
        case .read(let result): before = result["next_offset"] is Int ? nil : Self.body(result["text"] as? String ?? "")
        }
        var (sent, replacement) = (old, new)
        var edited = call("edit_file", ["path": path, "old_string": old, "new_string": new, "replace_all": all])
        var loose = false
        // Stage 3: an old_string that is not in the file word for word is looked for again with line numbers copied from
        // read_file taken off, quotes, dashes and odd spaces made plain, and trailing spaces, then indentation, ignored.
        // The text found is sent to the bridge as it is in the file, so its backup and checks are the same.
        if edited.failed && edited.text.contains("old_string not found"), let before {
            switch Self.locate(old, new, in: before) {
            case .one(let actual, let adjusted):
                (sent, replacement, loose) = (actual, adjusted, true)
                edited = call("edit_file", ["path": path, "old_string": actual, "new_string": adjusted, "replace_all": false])
            case .many(let rows):
                return missed(path, "old_string matches \(rows.count) places once spacing is ignored (lines \(rows.prefix(8).map(String.init).joined(separator: ", "))). Include more surrounding lines to make it unique.")
            case .none:
                // Already done: this same patch went through before and its new text is still there (a patch sent twice).
                if memory.applied.contains(relative(path) + "\u{0}" + new) && before.contains(new) {
                    memory.failedPatches[relative(path)] = nil
                    return LocalAgent.Output("No change needed: new_string is already in \(relative(path)) and old_string is not, so this patch was applied before. Do not send it again; go on with the task.")
                }
                let near = Self.closest(old, in: before).map { "\($0.0)|\($0.1)" }
                return missed(path, "Could not find a match for old_string in \(relative(path)).", near)
            }
        }
        if edited.failed {
            if edited.text.contains("old_string not found") {
                return missed(path, "Could not find a match for old_string in \(relative(path)).", before.map { Self.closest(old, in: $0).map { "\($0.0)|\($0.1)" } } ?? [])
            }
            if let count = edited.text.range(of: #"matches (\d+) places"#, options: .regularExpression).map({ edited.text[$0].split(separator: " ")[1] }) {
                return missed(path, "Found \(count) matches for old_string. Provide more context to make it unique, or use replace_all=true.")
            }
            return failure(edited, path)
        }
        memory.failedPatches[relative(path)] = nil
        memory.applied.insert(relative(path) + "\u{0}" + new)
        memory.seen.insert(fixed(path))
        var diff = "(the file is too long to show a diff; read_file the changed lines to see them)"
        if let before {
            let after = all && !loose ? before.replacingOccurrences(of: sent, with: replacement)
                            : before.range(of: sent).map { before.replacingCharacters(in: $0, with: replacement) } ?? before
            diff = Self.diff(before, after, name: relative(path))
            if diff.count > Self.diffCharacters { diff = String(diff.prefix(Self.diffCharacters)) + "\n[… diff cut …]" }
        }
        return checked(path, LocalAgent.Output("Patched \(relative(path))" + (loose ? " (old_string matched once spacing, quotes or line numbers were set aside)" : "") + ":\n" + diff))
    }

    // A patch that missed: the nearest lines to copy from, and from the third miss on one file, another way.
    func missed(_ path: String, _ message: String, _ near: [String] = []) -> LocalAgent.Output {
        let name = relative(path)
        let count = (memory.failedPatches[name] ?? 0) + 1
        memory.failedPatches[name] = count
        var answer: [String: Any] = ["error": message]
        if !near.isEmpty { answer["closest_lines"] = near }
        answer["hint"] = count >= 3
            ? "This is failed patch \(count) on \(name). Stop patching from memory: read_file it again and copy the exact lines, or rewrite the whole file with write_file."
            : "Re-read the file with read_file to get its current exact contents before retrying."
        return LocalAgent.Output(Self.text(answer), failed: true)
    }

    enum Match: Equatable { case one(String, String), many([Int]), none }

    // Where old_string is meant to be when it is not in the text word for word (see patch). .one gives the text as it
    // is in the file and new_string moved to the file's indentation when only the indentation differed.
    static func locate(_ old: String, _ new: String, in text: String) -> Match {
        var old = old, new = new
        let numbered = #"(?m)^ *\d+\|"#
        func isNumbered(_ value: String) -> Bool {
            let rows = value.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            return !rows.isEmpty && rows.allSatisfy { $0.range(of: #"^ *\d+\|"#, options: .regularExpression) != nil }
        }
        if isNumbered(old) {
            // Every numbered line of new_string too (lines it adds come without a number).
            old = old.replacingOccurrences(of: numbered, with: "", options: .regularExpression)
            new = new.replacingOccurrences(of: numbered, with: "", options: .regularExpression)
            let count = text.components(separatedBy: old).count - 1
            if count == 1 { return .one(old, new) }
        }
        let rows = text.components(separatedBy: "\n")
        var wanted = old.components(separatedBy: "\n"), lines = new.components(separatedBy: "\n")
        func blank(_ line: String?) -> Bool { line?.trimmingCharacters(in: .whitespaces).isEmpty == true }
        // Blank lines around old_string are not looked for; as many around new_string go with them.
        while wanted.count > 1, blank(wanted.first) { wanted.removeFirst(); if lines.count > 1, blank(lines.first) { lines.removeFirst() } }
        while wanted.count > 1, blank(wanted.last) { wanted.removeLast(); if lines.count > 1, blank(lines.last) { lines.removeLast() } }
        new = lines.joined(separator: "\n")
        for indentation in [false, true] {
            let keys = wanted.map { plain($0, indentation) }
            guard keys.contains(where: { !$0.isEmpty }), rows.count >= keys.count else { return .none }
            let starts = (0...(rows.count - keys.count)).filter { start in keys.indices.allSatisfy { plain(rows[start + $0], indentation) == keys[$0] } }
            if starts.count > 1 { return .many(starts.map { $0 + 1 }) }
            guard let start = starts.first else { continue }
            let actual = rows[start..<(start + keys.count)].joined(separator: "\n")
            guard indentation, let first = keys.firstIndex(where: { !$0.isEmpty }) else { return .one(actual, new) }
            let from = String(wanted[first].prefix { $0 == " " || $0 == "\t" }), to = String(rows[start + first].prefix { $0 == " " || $0 == "\t" })
            if from == to { return .one(actual, new) }
            let moved = new.components(separatedBy: "\n").map { line -> String in
                if line.trimmingCharacters(in: .whitespaces).isEmpty { return line }
                if line.hasPrefix(from) { return to + line.dropFirst(from.count) }
                return line
            }
            return .one(actual, moved.joined(separator: "\n"))
        }
        return .none
    }

    // A line compared loosely: curly quotes, dashes and odd spaces made plain, no trailing spaces; with
    // `indentation`, no leading spaces either and every run of spaces one space.
    static func plain(_ line: String, _ indentation: Bool) -> String {
        var line = String(line.map { character -> Character in
            switch character {
            case "\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}", "\u{2032}": return "'"
            case "\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}", "\u{2033}": return "\""
            case "\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{2015}", "\u{2212}": return "-"
            case "\u{00A0}", "\u{2007}", "\u{2009}", "\u{202F}", "\u{3000}": return " "
            default: return character
            }
        })
        while line.last == " " || line.last == "\t" || line.last == "\r" { line.removeLast() }
        guard indentation else { return line }
        return line.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
    }

    // The file's lines most like old_string's first real line (letter pairs in common), with their numbers.
    static func closest(_ old: String, in text: String, count: Int = 3) -> [(Int, String)] {
        guard let first = old.components(separatedBy: "\n").map({ plain($0, true) }).first(where: { $0.count >= 3 }) else { return [] }
        func pairs(_ value: String) -> [String: Int] {
            let characters = Array(value.lowercased())
            var counts: [String: Int] = [:]
            if characters.count > 1 { for index in 0..<(characters.count - 1) { counts[String(characters[index...index + 1]), default: 0] += 1 } }
            return counts
        }
        let target = pairs(first), size = target.values.reduce(0, +)
        guard size > 0 else { return [] }
        let scored = text.components(separatedBy: "\n").enumerated().compactMap { index, row -> (Double, Int, String)? in
            let mine = pairs(plain(row, true)), total = mine.values.reduce(0, +)
            guard total > 0 else { return nil }
            let shared = target.reduce(0) { $0 + min($1.value, mine[$1.key] ?? 0) }
            let score = 2 * Double(shared) / Double(size + total)
            return score >= 0.4 ? (score, index + 1, String(row.prefix(200))) : nil
        }
        return scored.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }.prefix(count).map { ($0.1, $0.2) }.sorted { $0.0 < $1.0 }
    }

    func write(_ arguments: [String: Any]) -> LocalAgent.Output {
        let arguments = Self.named(arguments)
        guard let path = arguments["path"] as? String, !path.isEmpty else { return Self.error("write_file: missing required field 'path'. Re-emit the tool call with both 'path' and 'content' set.") }
        guard let content = arguments["content"] as? String else {
            return Self.error("write_file: missing required field 'content' (a string). Re-emit the tool call with the full content.")
        }
        // Hermes's stale-overwrite guard: a file that is there and was not read in this run is not replaced blind.
        if !memory.seen.contains(fixed(path)), case .read = lines(path, from: 1, to: 1) {
            return Self.error("write_file would replace \(relative(path)), which you have not read in this task. Read it with read_file first (or change part of it with patch), then write it again.")
        }
        let written = call("write_file", ["path": path, "content": content])
        if written.failed { return failure(written, path) }
        memory.seen.insert(fixed(path))
        return checked(path, Self.json(["success": true, "path": relative(path), "bytes_written": (Self.decode(written.text) as? [String: Any])?["bytes"] as? Int ?? content.utf8.count]))
    }

    // Stage 8: an edit that went through is checked by the file's own syntax checker (Hermes lints after each edit), so a
    // broken file shows at once instead of at the test. The edit stays; the model is told to fix it.
    func checked(_ path: String, _ output: LocalAgent.Output) -> LocalAgent.Output {
        guard checks else { return output }
        let check = call("check_syntax", ["path": path])
        guard check.failed else { return output }
        return LocalAgent.Output(output.text + "\n\nSyntax check FAILED after this edit (the edit was saved; fix it before you finish):\n" + check.text)
    }

    enum Read { case read([String: Any]), failed(LocalAgent.Output) }
    // read_document with a line range: total_lines and the text after its "[lines a-b of n]" label.
    func lines(_ path: String, from: Int, to: Int) -> Read {
        let read = call("read_document", ["path": path, "start": from, "end": max(from, to), "max_chars": 200_000])
        guard !read.failed, let result = Self.decode(read.text) as? [String: Any] else {
            return .failed(read.text.contains("Not a regular file") ? listOrFail(path) : failure(read, path))
        }
        return .read(result)
    }

    // read_file on a folder lists it, like Hermes.
    func listOrFail(_ path: String) -> LocalAgent.Output {
        let listed = call("list_files", ["path": path])
        guard !listed.failed, let items = Self.decode(listed.text) as? [[String: Any]] else { return failure(listed, path) }
        let entries = items.prefix(500).map { ["path": relative($0["path"] as? String ?? ""), "size": $0["bytes"] as? Int ?? 0] }
        var answer: [String: Any] = ["path": relative(path), "is_directory": true, "entries": entries]
        if items.count > entries.count { answer["truncated"] = true }
        return Self.json(answer)
    }

    // A bridge error as Hermes's {"error": …}, with the same-name files the bridge found for a missing path.
    func failure(_ output: LocalAgent.Output, _ path: String) -> LocalAgent.Output {
        if let entry = (Self.decode(output.text) as? [String: Any])?["read_failed"] as? [String: Any] {
            var answer: [String: Any] = ["error": entry["error"] as? String ?? "read failed"]
            if let similar = entry["similar"] as? [String], !similar.isEmpty {
                answer["similar_files"] = similar.map(relative); answer["hint"] = "Did you mean one of similar_files?"
            } else if entry["hint"] != nil {
                answer["hint"] = "Not found. Check the path with search_files(target='files') or read_file on a folder."
            }
            return LocalAgent.Output(Self.text(answer), failed: true)
        }
        return Self.error(output.text.isEmpty ? "\(relative(path)): the tool failed" : output.text)
    }

    // One bridge call with the path made absolute in the folder, and the mistakes small models make with paths taken
    // care of (stage 3): an absolute path that lost its leading "/", and one written from "/" that is meant inside the
    // folder ("/app/users.py"), tried there again when the bridge finds it outside or missing. A write goes there only
    // as a new file in a folder that exists, so it never replaces a file the model did not name.
    func call(_ name: String, _ arguments: [String: Any]) -> LocalAgent.Output {
        var arguments = arguments
        let path = fixed(arguments["path"] as? String ?? "")
        arguments["path"] = path
        let output = bridge(name, arguments)
        guard output.failed, !folders.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else { return output }
        let missing = output.text.contains("outside linked roots") || output.text.contains("read_failed") || output.text.contains("No such file")
        let rest = String(path.drop { $0 == "/" })
        guard missing, !rest.isEmpty else { return output }
        let inside = base + "/" + rest
        if name == "write_file" {
            // A folder read as a file says "Not a regular file"; a missing one is not found, nor is a missing file.
            let parent = (inside as NSString).deletingLastPathComponent
            guard bridge("read_document", ["path": parent, "start": 1, "end": 1]).text.contains("Not a regular file"),
                  bridge("read_document", ["path": inside, "start": 1, "end": 1]).text.contains("read_failed") else { return output }
        }
        arguments["path"] = inside
        let again = bridge(name, arguments)
        return again.failed ? output : again
    }

    func fixed(_ path: String) -> String {
        var path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("`") || path.hasPrefix("\"") || path.hasPrefix("'") { path = path.trimmingCharacters(in: CharacterSet(charactersIn: "`\"'")) }
        while path.hasPrefix("./") { path.removeFirst(2) }
        if path.isEmpty || path == "." { return base }
        if path.hasPrefix("/") || path.hasPrefix("~") { return path }
        if folders.contains(where: { ("/" + path) == $0 || ("/" + path).hasPrefix($0 + "/") }) { return "/" + path }
        return base + "/" + path
    }

    // Argument names other tools use for the same thing (file_path, old_str, …), as Hermes's names.
    static func named(_ arguments: [String: Any]) -> [String: Any] {
        var arguments = arguments
        let other = ["path": ["file_path", "filepath", "file", "filename", "file_name", "target_file", "directory", "dir"],
                     "old_string": ["old_str", "old", "search", "old_text", "find"], "new_string": ["new_str", "new", "replacement", "new_text", "replace"],
                     "content": ["contents", "text", "file_text", "data", "code"], "pattern": ["query", "regex", "glob", "search_pattern", "name"]]
        for (name, others) in other where arguments[name] == nil {
            if let key = others.first(where: { arguments[$0] != nil }) { arguments[name] = arguments[key] }
        }
        return arguments
    }

    func relative(_ path: String) -> String {
        for base in folders {
            if path == base { return "." }
            if path.hasPrefix(base + "/") { return String(path.dropFirst(base.count + 1)) }
        }
        return path
    }

    // The text of a read without its first "[label]" line; a file's last newline ends its last line, it starts none.
    static func body(_ text: String) -> String {
        var text = Substring(text)
        if text.hasPrefix("["), let end = text.firstIndex(of: "\n") { text = text[text.index(after: end)...] }
        if text.hasSuffix("\n") { text = text.dropLast() }
        return String(text)
    }

    // One hunk from the first to the last changed line, three lines of context around it.
    static func diff(_ before: String, _ after: String, name: String) -> String {
        let old = before.components(separatedBy: "\n"), new = after.components(separatedBy: "\n")
        var head = 0
        while head < min(old.count, new.count) && old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < min(old.count, new.count) - head && old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        let from = max(0, head - 3), oldEnd = min(old.count, old.count - tail + 3), newEnd = min(new.count, new.count - tail + 3)
        var lines = ["--- a/\(name)", "+++ b/\(name)", "@@ -\(from + 1),\(oldEnd - from) +\(from + 1),\(newEnd - from) @@"]
        lines += old[from..<head].map { " " + $0 }
        lines += old[head..<(old.count - tail)].map { "-" + $0 }
        lines += new[head..<(new.count - tail)].map { "+" + $0 }
        lines += old[(old.count - tail)..<oldEnd].map { " " + $0 }
        return lines.joined(separator: "\n")
    }

    // Small models send numbers and flags as strings too ("20", "true").
    // Kept within ±1e9, so no line arithmetic on them can overflow.
    static func number(_ value: Any?) -> Int? {
        let found: Int?
        if let value = value as? Int { found = value }
        else if let value = value as? Double, value.isFinite, abs(value) < 1e15 { found = Int(value) }
        else { found = (value as? String).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } }
        return found.map { min(max($0, -1_000_000_000), 1_000_000_000) }
    }
    static func flag(_ value: Any?) -> Bool {
        if let value = value as? Bool { return value }
        return ["true", "1", "yes"].contains((value as? String ?? "").lowercased())
    }
    static func decode(_ text: String) -> Any? { try? JSONSerialization.jsonObject(with: Data(text.utf8)) }
    static func text(_ object: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
    static func json(_ object: [String: Any]) -> LocalAgent.Output { LocalAgent.Output(text(object)) }
    static func error(_ message: String) -> LocalAgent.Output { LocalAgent.Output(text(["error": message]), failed: true) }
}
