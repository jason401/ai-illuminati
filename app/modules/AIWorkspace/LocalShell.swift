import Foundation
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
        LocalAgent.Output("terminal is not built yet", failed: true)
    }

    /// check_syntax after an edit: the file's own checker when this Mac has it (Python py_compile, Swift `swiftc -parse`,
    /// JavaScript `node --check`, JSON, property lists, shell `-n`), run without writing anything. nil: it passes, or there
    /// is no checker for this kind of file; else the checker's message.
    public static func syntax(_ path: String, cancellation: DebateCancellation? = nil) -> String? { nil }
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
        LocalAgent.Output("find_files is not built yet", failed: true)
    }

    /// list_dir. Arguments: `path` (default `base`), `depth` (1 to 3, default 1), `hidden` (default false). Folders first,
    /// one line each as find_files, indented by depth; at most 500 lines.
    public static func list(_ arguments: [String: Any], roots: [String], base: String) -> LocalAgent.Output {
        LocalAgent.Output("list_dir is not built yet", failed: true)
    }

    /// spotlight_search: macOS Spotlight (mdfind -onlyin each root) for words in file names and contents, PDFs and Office
    /// files included. Arguments: `query`, `path` (default all roots), `kind` (e.g. "pdf", "image", "presentation",
    /// "folder"; optional), `limit` (default 20, at most 200). Lines as find_files.
    public static func spotlight(_ arguments: [String: Any], roots: [String], base: String) -> LocalAgent.Output {
        LocalAgent.Output("spotlight_search is not built yet", failed: true)
    }
}

extension WorkspaceInvocation {
    /// A local model's terminal for this answer, or nil where a CLI would get no shell: below Write + execute, or with
    /// the terminal off for this AI (Settings by AI). The app adds the Full Auto guards to `environment`.
    public var localShell: LocalShell.Setup? { nil }
}
