import Foundation
import Darwin
import AILocalization
import AIAccounts
import AIRuntime

// Stage 8 of docs/LOCAL_AGENT_PLAN.md: a local model's terminal and file finding, under the same folder rules the
// CLIs get. The model's loop (AIRuntime's LocalHands) only sees their results; what may run and where it may write is
// decided here, from the answer's folders and level, like `arguments(provider:…)` does for the CLIs.
public enum LocalShell {
    // Where one answer's commands run and what they may touch.
    public struct Setup {
        public var folder: String                    // the working folder (relative paths start here)
        public var writable: [String]                // the only places a command may write (and the temporary folders)
        public var denied: [String]                  // never written, even inside `writable` (Git internals, knowledge)
        public var closed: [String] = []             // never read (Enterprise records: WorkspaceInvocation.closedReads)
        public var network: Bool                     // false: no network for the command
        public var environment: [String: String]     // the app adds Full Auto's guards (no Git credentials, rm → Trash)
        public init(folder: String, writable: [String], denied: [String] = [], network: Bool, environment: [String: String]) {
            self.folder = folder; self.writable = writable; self.denied = denied; self.network = network; self.environment = environment
        }
    }

    /// terminal: `/bin/zsh -c command` in `setup.folder` under sandbox-exec (writes only in `setup.writable` and the
    /// temporary folders, never in `setup.denied`; no network unless `setup.network`), stdin closed, in its own process
    /// group that is ended on cancellation or after `timeout`. The result is stdout and stderr together, then a last
    /// line "[exit status N]" (or "[stopped after N s]"), cut to `limit` characters keeping the start (40 %) and the end.
    /// Failed when the status is not 0.
    public static func run(_ command: String, setup: Setup, timeout: TimeInterval = 180, limit: Int = 50_000,
                           cancellation: DebateCancellation? = nil) -> LocalAgent.Output {
        do {
            let result = try execute("/usr/bin/sandbox-exec", ["-p", profile(setup), "/bin/zsh", "-c", command],
                                     folder: setup.folder, environment: setup.environment, timeout: timeout,
                                     cancellation: cancellation, capture: .forText(limit))
            let footer = result.footer
            let output = result.capture.text(limit: limit)
            return LocalAgent.Output(output.isEmpty || output.hasSuffix("\n") ? output + footer : output + "\n" + footer,
                                     failed: result.stopped != nil || result.status != 0)
        } catch {
            return LocalAgent.Output(L("터미널을 시작할 수 없습니다.", "Could not run the terminal.") + " " + error.localizedDescription,
                                     failed: true)
        }
    }

    /// check_syntax after an edit: the file's own checker when this Mac has it (Python compile, Swift `swiftc -parse`,
    /// JavaScript `node --check`, JSON, property lists, shell `-n`), run without writing anything. nil: it passes, or there
    /// is no checker for this kind of file; else the checker's message.
    public static func syntax(_ path: String, cancellation: DebateCancellation? = nil) -> String? {
        let file = URL(fileURLWithPath: path).standardizedFileURL
        let command: String, arguments: [String]
        let search = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        switch file.pathExtension.lowercased() {
        case "py", "pyw":
            command = "python3"
            arguments = ["-I", "-S", "-c", "import sys; p = sys.argv[1]; compile(open(p, 'rb').read(), p, 'exec')", file.path]
        case "swift": command = "swiftc"; arguments = ["-parse", file.path]
        case "js", "mjs", "cjs": command = "node"; arguments = ["--check", file.path]
        case "plist": command = "plutil"; arguments = ["-lint", "--", file.path]
        case "sh", "bash", "zsh", "command":
            command = syntaxShell(file)
            arguments = (command == "zsh" ? ["-f"] : []) + ["-n", file.path]
        case "json":
            do {
                _ = try JSONSerialization.jsonObject(with: Data(contentsOf: file), options: .fragmentsAllowed)
                return nil
            } catch {
                return (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription
            }
        default: return nil
        }
        let fm = FileManager.default
        guard let executable = search.filter({ $0.hasPrefix("/") }).map({ $0 + "/" + command })
            .first(where: fm.isExecutableFile(atPath:)) else { return nil }
        let environment = ["PATH": search.filter { $0.hasPrefix("/") }.joined(separator: ":"),
                           "HOME": AccountStore.home, "TMPDIR": NSTemporaryDirectory()]
        let setup = Setup(folder: file.deletingLastPathComponent().path, writable: [], network: false, environment: environment)
        do {
            let result = try execute("/usr/bin/sandbox-exec", ["-p", profile(setup), executable] + arguments,
                                     folder: setup.folder, environment: environment, timeout: 20,
                                     cancellation: cancellation, capture: .forText(8_000))
            guard result.status != 0 || result.stopped != nil else { return nil }
            let message = result.capture.text(limit: 8_000).trimmingCharacters(in: .whitespacesAndNewlines)
            return result.stopped != nil || message.isEmpty ? [message, result.footer].filter { !$0.isEmpty }.joined(separator: "\n") : message
        } catch {
            return error.localizedDescription
        }
    }
    private static func syntaxShell(_ file: URL) -> String {
        let shells = ["sh", "bash", "zsh"]
        let fallback = file.pathExtension.lowercased() == "command" ? "zsh" : file.pathExtension.lowercased()
        guard let handle = try? FileHandle(forReadingFrom: file) else { return fallback }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: 256),
              let first = String(decoding: bytes, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).first,
              first.hasPrefix("#!") else { return fallback }
        let words = first.dropFirst(2).split(whereSeparator: \.isWhitespace)
        let executables = words.map { (String($0) as NSString).lastPathComponent }
        if executables.first == "env" { return executables.dropFirst().first(where: shells.contains) ?? fallback }
        return executables.first.flatMap { shells.contains($0) ? $0 : nil } ?? fallback
    }

    private static func profile(_ setup: Setup) -> String {
        let quote = WorkspaceInvocation.jsonArgument
        let writable = setup.writable.filter { $0.hasPrefix("/") }.map { WorkspacePath.resolvedPrefix($0) }
            + ["/private/tmp", "/private/var/folders"]
        let allows = Set(writable).sorted().map { "(subpath \(quote($0)))" }.joined(separator: " ")
        let denied = Set(setup.denied.filter { $0.hasPrefix("/") }.flatMap {
            [$0, WorkspacePath.resolvedPrefix($0)]
        })
        var rules = [
            "(version 1)", "(allow default)", "(deny file-write*)",
            #"(allow file-write* "# + allows + #" (literal "/dev/null") (literal "/dev/dtracehelper") (regex #"^/dev/tty[^/]*$"))"#
        ]
        if !denied.isEmpty {
            let paths = denied.sorted().map { "(subpath \(quote($0)))" }.joined(separator: " ")
            rules.append("(deny file-write* \(paths))")
            // Prevent moving a writable parent out of the way and changing a protected path under its new name.
            var ancestors = Set<String>()
            for path in denied {
                var parent = (path as NSString).deletingLastPathComponent
                while !parent.isEmpty && parent != "/" && ancestors.insert(parent).inserted {
                    parent = (parent as NSString).deletingLastPathComponent
                }
            }
            if !ancestors.isEmpty {
                let anchors = ancestors.sorted().map { "(literal \(quote($0)))" }.joined(separator: " ")
                rules.append("(deny file-write-create file-write-unlink \(anchors))")
            }
        }
        let closed = Set(setup.closed.filter { $0.hasPrefix("/") }.flatMap { [$0, WorkspacePath.resolvedPrefix($0)] })
        if !closed.isEmpty { rules.append("(deny file-read* \(closed.sorted().map { "(subpath \(quote($0)))" }.joined(separator: " ")))") }
        if !setup.network { rules.append("(deny network*)") }
        return rules.joined(separator: "\n")
    }

    fileprivate struct Capture {
        let headLimit: Int
        var tailLimit = 0
        var head = Data(), tail = Data()
        var omitted = false

        static func forText(_ limit: Int) -> Capture {
            // Leave room for multibyte UTF-8 on each side before applying the character limit.
            let bytes = min(max(0, limit), Int.max / 8) * 4
            return Capture(headLimit: bytes, tailLimit: bytes)
        }

        mutating func append(_ bytes: ArraySlice<UInt8>) {
            let headCount = min(headLimit - head.count, bytes.count)
            head.append(contentsOf: bytes.prefix(headCount))
            let remainder = bytes.dropFirst(headCount)
            let overflow = remainder.count - (tailLimit - tail.count)
            if overflow > 0 {
                omitted = true
                tail.removeFirst(min(overflow, tail.count))
            }
            tail.append(contentsOf: remainder.suffix(tailLimit))
        }

        func text(limit: Int) -> String {
            let limit = max(0, limit)
            let first = String(decoding: head, as: UTF8.self)
            let last = String(decoding: tail, as: UTF8.self)
            if !omitted {
                let whole = String(decoding: head + tail, as: UTF8.self)
                if whole.count <= limit { return whole }
                return Self.cut(first: whole, last: whole, limit: limit)
            }
            return Self.cut(first: first, last: last, limit: limit)
        }

        private static func cut(first: String, last: String, limit: Int) -> String {
            let marker = "\n" + L("[출력 일부 생략]", "[output truncated]") + "\n"
            let showMarker = limit >= marker.count + 5
            let available = limit - (showMarker ? marker.count : 0)
            let beginning = Int(Double(available) * 0.4)
            return String(first.prefix(beginning)) + (showMarker ? marker : "") + String(last.suffix(available - beginning))
        }
    }

    fileprivate struct Result {
        var status: Int32
        var stopped: TimeInterval?
        var capture: Capture

        var footer: String {
            if let stopped {
                let seconds = stopped < 1 ? String(format: "%.2f", stopped) : String(format: "%.1f", stopped)
                return L("[\(seconds)초 후 중지]", "[stopped after \(seconds) s]")
            }
            return L("[종료 상태 \(status)]", "[exit status \(status)]")
        }
    }

    fileprivate static func execute(_ executable: String, _ arguments: [String], folder: String,
                                    environment: [String: String], timeout: TimeInterval,
                                    cancellation: DebateCancellation?, capture: Capture, mergeError: Bool = true) throws -> Result {
        if cancellation?.isCancelled == true || !timeout.isFinite || timeout <= 0 {
            return Result(status: 128 + SIGKILL, stopped: 0, capture: capture)
        }
        let argv = [executable] + arguments
        let envp = environment.map { "\($0.key)=\($0.value)" }
        guard !([folder] + argv + envp).contains(where: { $0.utf8.contains(0) }) else { throw POSIXError(.EINVAL) }

        var files: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        try check(posix_spawn_file_actions_init(&files))
        defer { posix_spawn_file_actions_destroy(&files) }
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }

        let pipe = Pipe()
        let reader = pipe.fileHandleForReading, writer = pipe.fileHandleForWriting
        let fd = reader.fileDescriptor, output = writer.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw posixError(errno) }
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            try check(posix_spawn_file_actions_addchdir(&files, folder))
        } else {
            try check(posix_spawn_file_actions_addchdir_np(&files, folder))
        }
        #else
        try check(posix_spawn_file_actions_addchdir_np(&files, folder))
        #endif
        try check(posix_spawn_file_actions_addopen(&files, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        try check(posix_spawn_file_actions_adddup2(&files, output, STDOUT_FILENO))
        if mergeError {
            try check(posix_spawn_file_actions_adddup2(&files, output, STDERR_FILENO))
        } else {
            try check(posix_spawn_file_actions_addopen(&files, STDERR_FILENO, "/dev/null", O_WRONLY, 0))
        }
        try check(posix_spawnattr_setpgroup(&attributes, 0))
        try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)))

        var pid: pid_t = 0
        var argvPointers = argv.map { strdup($0) } + [nil]
        var envPointers = envp.map { strdup($0) } + [nil]
        defer { argvPointers.forEach { free($0) }; envPointers.forEach { free($0) } }
        guard argvPointers.dropLast().allSatisfy({ $0 != nil }), envPointers.dropLast().allSatisfy({ $0 != nil }) else {
            throw POSIXError(.ENOMEM)
        }
        let start = ProcessInfo.processInfo.systemUptime
        try check(posix_spawn(&pid, executable, &files, &attributes, &argvPointers, &envPointers))

        var status: Int32 = 0
        var result = Result(status: 0, stopped: nil, capture: capture)
        var buffer = [UInt8](repeating: 0, count: 16_384)
        func drain() -> Int {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 { result.capture.append(buffer.prefix(count)) }
            return count
        }

        // Observe exit without reaping: the leader's PID still identifies the group when we signal it.
        // Also clean up background jobs when the foreground command exits normally.
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var waitError: Int32 = 0
        do {
            try writer.close()
            while true {
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                if elapsed >= timeout || cancellation?.isCancelled == true {
                    result.stopped = elapsed
                    break
                }
                var info = siginfo_t()
                if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == -1 {
                    if errno == EINTR { continue }
                    waitError = errno
                    break
                }
                if info.si_pid != 0 { break }
                if descriptor.fd == -1 {
                    usleep(20_000)
                } else if poll(&descriptor, 1, 20) > 0 && drain() == 0 {
                    descriptor.fd = -1
                }
            }
        } catch {
            waitError = EIO
        }
        if waitError != ECHILD {
            kill(-pid, SIGKILL)
            while waitpid(pid, &status, 0) == -1 {
                if errno != EINTR { throw posixError(errno) }
            }
        }
        try check(waitError)
        // Only buffered output remains. Bound the final drain even if a descendant changed process groups.
        for _ in 0..<64 { if drain() <= 0 { break } }
        let signal = status & 0x7f
        result.status = signal == 0 ? (status >> 8) & 0xff : 128 + signal
        return result
    }

    private static func posixError(_ code: Int32) -> POSIXError { POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }

    private static func check(_ code: Int32) throws {
        if code != 0 { throw posixError(code) }
    }

}

private enum WorkspacePath {
    static func existing(_ path: String) -> String? {
        guard !path.utf8.contains(0), let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(validatingUTF8: resolved)
    }

    // Seatbelt uses kernel paths. Resolve the nearest existing parent for paths that may be created later.
    static func resolvedPrefix(_ path: String) -> String {
        if let actual = existing(path) { return actual }
        let path = path as NSString
        let parent = path.deletingLastPathComponent
        guard !parent.isEmpty, parent != path as String else { return path as String }
        return (resolvedPrefix(parent) as NSString).appendingPathComponent(path.lastPathComponent)
    }

    // Preserve the final component (a link's own name) while comparing its parent in kernel form.
    static func displayPath(_ path: String) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        guard let actual = existing(parent) else { return path }
        return (actual as NSString).appendingPathComponent((path as NSString).lastPathComponent)
    }

    static func contains(_ root: String, _ path: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? root : root + "/")
    }
}

// Finding files the way the bridge's list_files cannot: by path, kind, date and size, and through Spotlight. Only inside
// `roots` (the answer's linked folders, symbolic links not followed out of them); paths in results are relative to `base`.
public enum FileFinder {
    /// find_files. Arguments: `pattern` (glob; with a "/" it matches the path relative to `path`, "**" crosses folders;
    /// without one it matches the name; default "*"), `path` (default `base`), `type` ("file", "folder" or "any"; default
    /// "file"), `modified_within_days`, `modified_before_days`, `min_bytes`, `max_bytes`, `sort` ("name", "modified" newest
    /// first, "size" largest first; default "name"), `limit` (default 50, at most 500), `offset`, `hidden` (default false).
    /// One line per hit: "relative/path  12.3 KB  2026-12-01 14:02" (a folder ends in "/"), then "[N of M shown …]" when cut.
    public static func find(_ arguments: [String: Any], roots: [String], base: String) -> LocalAgent.Output {
        do {
            let hidden = arguments["hidden"] as? Bool ?? false
            let scope = Scope(roots: roots, base: base)
            let start = try scope.start(arguments["path"] as? String ?? base, hidden: hidden)
            let pattern = (arguments["pattern"] as? String ?? "*").lowercased()
            let type = arguments["type"] as? String ?? "file"
            let offset = max(0, arguments["offset"] as? Int ?? 0)
            let limit = min(500, max(1, arguments["limit"] as? Int ?? 50))
            let now = Date()
            let within = days(arguments["modified_within_days"]).map { now.addingTimeInterval(-$0 * 86_400) }
            let before = days(arguments["modified_before_days"]).map { now.addingTimeInterval(-$0 * 86_400) }
            let minSize = (arguments["min_bytes"] as? NSNumber) as? Int64
            let maxSize = (arguments["max_bytes"] as? NSNumber) as? Int64
            let scanned = try walk(start, scope: scope, hidden: hidden) { entry in
                if type == "file", entry.directory { return false }
                if type == "folder", !entry.directory { return false }
                if let within, !(entry.modified.map { $0 >= within } ?? false) { return false }
                if let before, !(entry.modified.map { $0 <= before } ?? false) { return false }
                if let minSize, !(entry.size.map { $0 >= minSize } ?? false) { return false }
                if let maxSize, !(entry.size.map { $0 <= maxSize } ?? false) { return false }
                let relative = start == entry.path ? entry.name : relativePath(entry.path, to: start)
                return matches(pattern, name: entry.name, relative: relative)
            }
            let sorted = scanned.entries.sorted { lhs, rhs in
                switch arguments["sort"] as? String {
                case "modified":
                    let a = lhs.modified ?? .distantPast, b = rhs.modified ?? .distantPast
                    if a != b { return a > b }
                case "size":
                    let a = lhs.size ?? 0, b = rhs.size ?? 0
                    if a != b { return a > b }
                default: break
                }
                return nameOrder(lhs, rhs)
            }
            let page = Array(sorted.dropFirst(offset).prefix(limit))
            return render(page.map { ($0, 0) }, scope: scope, total: sorted.count, offset: offset, capped: scanned.capped)
        } catch {
            return LocalAgent.Output(error.localizedDescription, failed: true)
        }
    }

    /// list_dir. Arguments: `path` (default `base`), `depth` (1 to 3, default 1), `hidden` (default false). Folders first,
    /// one line each as find_files, indented by depth; at most 500 lines.
    public static func list(_ arguments: [String: Any], roots: [String], base: String) -> LocalAgent.Output {
        do {
            let hidden = arguments["hidden"] as? Bool ?? false
            let scope = Scope(roots: roots, base: base)
            let start = try scope.start(arguments["path"] as? String ?? base, hidden: hidden)
            let depth = min(3, max(1, arguments["depth"] as? Int ?? 1))
            guard let entry = Entry(start), entry.directory else {
                throw WorkspaceError.make(L("폴더를 지정하세요.", "Choose a directory.") + " " + start)
            }
            let scanned = try walk(start, scope: scope, hidden: hidden, depth: depth) { _ in true }
            let children = Dictionary(grouping: scanned.entries) { ($0.path as NSString).deletingLastPathComponent }
            var page: [(Entry, Int)] = []
            func addChildren(_ directory: String, indent: Int) {
                let sorted = children[directory, default: []].sorted {
                    $0.directory != $1.directory ? $0.directory : nameOrder($0, $1)
                }
                for child in sorted {
                    if page.count == 500 { break }
                    page.append((child, indent))
                    if child.directory, indent + 1 < depth { addChildren(child.path, indent: indent + 1) }
                }
            }
            addChildren(start, indent: 0)
            return render(page, scope: scope, total: scanned.entries.count, capped: scanned.capped)
        } catch {
            return LocalAgent.Output(error.localizedDescription, failed: true)
        }
    }

    /// spotlight_search: macOS Spotlight (mdfind -onlyin each root) for words in file names and contents, PDFs and Office
    /// files included. Arguments: `query`, `path` (default all roots), `kind` (e.g. "pdf", "image", "presentation",
    /// "folder"; optional), `limit` (default 20, at most 200). Lines as find_files.
    public static func spotlight(_ arguments: [String: Any], roots: [String], base: String) -> LocalAgent.Output {
        let query = (arguments["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return LocalAgent.Output(L("Spotlight 검색어를 입력하세요.", "Enter a Spotlight query."), failed: true) }
        let scope = Scope(roots: roots, base: base)
        let limit = min(200, max(1, arguments["limit"] as? Int ?? 20))
        let kind = (arguments["kind"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // The leading space keeps a query starting with "-" from being parsed as a flag.
        let search = " " + query + (kind.isEmpty ? "" : " kind:" + WorkspaceInvocation.jsonArgument(kind))
        do {
            let selected = try (arguments["path"] as? String).map { try scope.start($0, hidden: false) }
            let starts = selected.map { [$0] } ?? scope.roots.filter { scope.allows($0, hidden: false) }
            guard !starts.isEmpty else { throw Scope.outside(selected ?? base) }
            var entries: [Entry] = [], seen = Set<String>()
            var scanned = 0, capped = false
            let deadline = ProcessInfo.processInfo.systemUptime + 20
            for start in starts {
                guard scanned < scanLimit else { capped = true; break }
                let directory = Entry(start)?.directory == true ? start : (start as NSString).deletingLastPathComponent
                let result = try LocalShell.execute("/usr/bin/mdfind", ["-0", "-onlyin", directory, "-interpret", search],
                    folder: directory, environment: ProcessInfo.processInfo.environment,
                    timeout: deadline - ProcessInfo.processInfo.systemUptime, cancellation: nil,
                    capture: LocalShell.Capture(headLimit: 16 * 1_024 * 1_024), mergeError: false)
                guard result.status == 0 || result.stopped != nil else {
                    throw WorkspaceError.make(L("Spotlight 검색에 실패했습니다.", "Spotlight search failed.") + " " + result.footer)
                }
                let data = result.capture.head
                let complete = data.lastIndex(of: 0).map { data[...$0] } ?? Data()
                for bytes in complete.split(separator: 0) {
                    if scanned == scanLimit { capped = true; break }
                    scanned += 1
                    let path = String(decoding: bytes, as: UTF8.self)
                    let displayed = WorkspacePath.displayPath(path)
                    guard let real = WorkspacePath.existing(path), WorkspacePath.contains(start, real),
                          scope.allows(displayed, hidden: false), scope.allows(real, hidden: false),
                          let entry = Entry(real, path: displayed), !entry.hidden, seen.insert(real).inserted else { continue }
                    entries.append(entry)
                }
                if result.stopped != nil || result.capture.omitted { capped = true; break }
            }
            return render(entries.prefix(limit).map { ($0, 0) }, scope: scope, total: entries.count, capped: capped)
        } catch {
            return LocalAgent.Output(error.localizedDescription, failed: true)
        }
    }
    private static let scanLimit = 200_000

    private struct Scope {
        let roots: [String]
        let base: String
        let support = WorkspacePath.resolvedPrefix(AccountStore.supportDir)
        let accounts = WorkspacePath.resolvedPrefix(AccountStore.accountsDir)

        init(roots: [String], base: String) {
            var seen = Set<String>()
            self.roots = roots.compactMap(WorkspacePath.existing).filter { seen.insert($0).inserted }
            self.base = WorkspacePath.resolvedPrefix(base)
        }

        static func outside(_ path: String) -> NSError {
            WorkspaceError.make(L("경로가 연결된 폴더 밖에 있거나 검색할 수 없습니다.", "Path is outside the linked roots or excluded from search.") + " " + path)
        }

        func start(_ path: String, hidden: Bool) throws -> String {
            let requested = path.hasPrefix("/") ? path : (base as NSString).appendingPathComponent(path)
            guard let real = WorkspacePath.existing(requested), allows(real, hidden: hidden),
                  !Self.restricted(requested), hidden || Entry(real)?.hidden != true else {
                throw Self.outside(path)
            }
            return real
        }

        func allows(_ path: String, hidden: Bool) -> Bool {
            guard !WorkspacePath.contains(accounts, path), !Self.restricted(path) else { return false }
            return roots.contains { root in
                guard WorkspacePath.contains(root, path) else { return false }
                if WorkspacePath.contains(support, path), !isLinkedWorkFolder(root) { return false }
                return path == root || hidden || !relativePath(path, to: root).split(separator: "/").contains { $0.hasPrefix(".") }
            }
        }

        // Private app state is never walked. Explicit links to the user files kept under it still work.
        private func isLinkedWorkFolder(_ root: String) -> Bool {
            guard WorkspacePath.contains(support, root), root != support else { return false }
            let parts = relativePath(root, to: support).split(separator: "/")
            guard parts.count >= 3 else { return false }
            return parts[0] == "worktrees" || (parts[0] == "chats" && parts[1].hasSuffix(".work") && parts[2] == "files")
        }

        private static func restricted(_ path: String) -> Bool {
            let parts = path.split(separator: "/")
            return parts.contains { $0.lowercased() == ".git" } || parts.dropLast().contains(where: package)
        }
    }

    private struct Entry {
        let path: String
        let directory: Bool
        let hidden: Bool
        let modified: Date?
        let size: Int64?
        var name: String { (path as NSString).lastPathComponent }

        init?(_ actual: String, path: String? = nil) {
            guard let info = try? URL(fileURLWithPath: actual).resourceValues(
                forKeys: [.isDirectoryKey, .isRegularFileKey, .isHiddenKey, .contentModificationDateKey, .fileSizeKey]),
                info.isDirectory == true || info.isRegularFile == true else { return nil }
            self.path = path ?? actual
            directory = info.isDirectory == true
            hidden = info.isHidden == true
            modified = info.contentModificationDate
            size = directory ? nil : info.fileSize.map(Int64.init)
        }
    }

    private static func package(_ name: Substring) -> Bool {
        let name = name.lowercased()
        return name.hasSuffix(".app") || name.hasSuffix(".bundle")
    }

    private static func walk(_ start: String, scope: Scope, hidden: Bool, depth: Int = .max,
                             matches: (Entry) -> Bool) throws -> (entries: [Entry], capped: Bool) {
        guard let first = Entry(start) else {
            throw WorkspaceError.make(L("경로를 읽을 수 없습니다.", "Could not read the path.") + " " + start)
        }
        if !first.directory { return (matches(first) ? [first] : [], false) }
        if package(Substring(first.name)) { return ([], false) }
        var scanError: Error?
        let options: FileManager.DirectoryEnumerationOptions = hidden ? [] : [.skipsHiddenFiles]
        guard let enumerator = FileManager.default.enumerator(at: URL(fileURLWithPath: start, isDirectory: true),
            includingPropertiesForKeys: [.isSymbolicLinkKey], options: options, errorHandler: { url, error in
                if url.path == start { scanError = error; return false }
                return true
            }) else {
            throw WorkspaceError.make(L("폴더를 읽을 수 없습니다.", "Could not read the directory.") + " " + start)
        }
        var entries: [Entry] = []
        var scanned = 0
        for case let url as URL in enumerator {
            if scanned == scanLimit { return (entries, true) }
            scanned += 1
            // Use kernel paths for scope checks even when Foundation shortens /private/tmp to /tmp.
            let path = url.path
            guard let real = WorkspacePath.existing(path) else { enumerator.skipDescendants(); continue }
            let name = url.lastPathComponent
            let link = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
            if link || enumerator.level >= depth || package(Substring(name)) || package(Substring((real as NSString).lastPathComponent)) {
                enumerator.skipDescendants()
            }
            let displayed = WorkspacePath.displayPath(path)
            guard scope.allows(displayed, hidden: hidden), scope.allows(real, hidden: hidden),
                  let entry = Entry(real, path: displayed), hidden || !entry.hidden else {
                enumerator.skipDescendants()
                continue
            }
            if matches(entry) { entries.append(entry) }
        }
        if let scanError { throw scanError }
        return (entries, false)
    }

    private static func days(_ value: Any?) -> Double? {
        guard let days = (value as? NSNumber)?.doubleValue, days.isFinite, days >= 0 else { return nil }
        return days
    }

    private static func matches(_ pattern: String, name: String, relative: String) -> Bool {
        if !pattern.contains("/") { return fnmatch(pattern, name.lowercased(), FNM_CASEFOLD) == 0 }
        let path = relative.lowercased().split(separator: "/").map(String.init)
        // Globstar may consume zero or more whole path components. Ordinary globs stay within a component.
        var positions: Set<Int> = [0]
        for part in pattern.split(separator: "/") {
            if part == "**", let first = positions.min() {
                positions = Set(first...path.count)
            } else {
                positions = Set(positions.compactMap { index in
                    index < path.count && fnmatch(String(part), path[index], FNM_CASEFOLD) == 0 ? index + 1 : nil
                })
            }
            if positions.isEmpty { return false }
        }
        return positions.contains(path.count)
    }

    private static func relativePath(_ path: String, to base: String) -> String {
        if path == base { return "." }
        if WorkspacePath.contains(base, path) { return String(path.dropFirst(base == "/" ? 1 : base.count + 1)) }
        let from = base.split(separator: "/"), to = path.split(separator: "/")
        let common = zip(from, to).prefix { $0 == $1 }.count
        return (Array(repeating: "..", count: from.count - common) + to.dropFirst(common).map(String.init)).joined(separator: "/")
    }

    private static func nameOrder(_ lhs: Entry, _ rhs: Entry) -> Bool {
        let order = lhs.name.localizedStandardCompare(rhs.name)
        return order == .orderedSame ? lhs.path < rhs.path : order == .orderedAscending
    }

    private static func render(_ entries: [(Entry, Int)], scope: Scope, total: Int,
                               offset: Int = 0, capped: Bool) -> LocalAgent.Output {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = .current
        date.dateFormat = "yyyy-MM-dd HH:mm"
        let sizes = ByteCountFormatter()
        sizes.countStyle = .file
        sizes.allowsNonnumericFormatting = false
        var lines = entries.map { entry, indent in
            let path = relativePath(entry.path, to: scope.base)
                .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\r")
            let size = entry.size.map { sizes.string(fromByteCount: $0) } ?? "—"
            let modified = entry.modified.map { date.string(from: $0) } ?? "—"
            return String(repeating: "  ", count: indent) + path + (entry.directory ? "/" : "") + "  " + size + "  " + modified
        }
        if lines.count < total || offset > 0 || capped {
            let skipped = offset > 0 ? L(", \(offset)개 건너뜀", ", offset \(offset)") : ""
            let partial = capped ? L(", 검색 한도에 도달함", ", scan limit reached") : ""
            lines.append(L("[\(total)개 중 \(lines.count)개 표시\(skipped)\(partial)]", "[\(lines.count) of \(total) shown\(skipped)\(partial)]"))
        }
        if lines.isEmpty { lines.append(L("일치하는 항목이 없습니다.", "No matching entries.")) }
        return LocalAgent.Output(lines.joined(separator: "\n"))
    }

}

extension WorkspaceInvocation {
    /// A local model's terminal for this answer, or nil where a CLI would get no shell: below Write + execute, or with
    /// the terminal off for this AI (Settings by AI). The app supplies the synced knowledge path and Full Auto environment.
    public var localShell: LocalShell.Setup? {
        guard level == .execute, account.map({ AICapabilities.rule($0, .terminal) != .off }) ?? true,
              let backupPath, let backup = try? WorkspaceBackup.load(backupPath),
              backup.roots == (binding.projectRunID == nil ? binding.roots : binding.roots.filter { $0.writable == true }),
              !backup.restored else { return nil }
        let writable = executionFolders
        let support = AccountStore.supportDir
        let linked = binding.roots.filter { $0.directory && !WorkspacePath.contains(support, $0.path) }
        guard let folder = binding.project.flatMap({ $0.isFolderless ? nil : $0.root })
            ?? linked.first(where: { $0.writable == true })?.path ?? linked.first?.path ?? writable.first else { return nil }
        let knowledge = ["skills", "memory", "projects", "knowledge-candidates.jsonl", "knowledge-reviews.json",
                         "knowledge-review-attempt.json", "knowledge-review.log", "knowledge-sync.json"].map { support + "/" + $0 }
        let denied = (binding.project?.protectedPaths ?? []) + writable.map { $0 + "/.git" } + knowledge
        var setup = LocalShell.Setup(folder: folder, writable: writable, denied: denied, network: binding.fullAccessActive,
                                     environment: ProcessInfo.processInfo.environment)
        setup.closed = closedReadPaths
        return setup
    }
}
