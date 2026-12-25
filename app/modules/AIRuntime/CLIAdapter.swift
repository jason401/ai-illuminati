import Foundation
import AIAccounts

// Where the AI tools themselves live: the user's own home (not the app's test home), as each tool installs itself.
public enum ToolHome {
    public static var path: String { FileManager.default.homeDirectoryForCurrentUser.path }
    public static var agyInstalled: Bool { FileManager.default.isExecutableFile(atPath: path + "/.local/bin/agy") }
}

// What one provider's command line tool needs to be known for: its program, its arguments and environment, how its
// output is read, its stream events, the model it says it ran and the pictures it drew. Answerer keeps the rest
// (cancellation, time limit, the process, steering, progress, running Codex's app-server). Claude (A3), Codex (A4) and
// Gemini (A5) are here (docs/MODEL_HUB_PLAN.md M9); A6 moved CloudModels', CloudEffort's, CloudPick's, Eye's and
// TokenLedger's provider switches here too, so the rest of AIRuntime asks the adapter or ProviderTraits.
protocol CLIAdapter {
    var binary: String? { get }
    /// What the call makes for itself before its arguments and where it runs (Gemini: its pictures copied into a folder its
    /// prompt names, a folder for its tool rules). Throws ModelFailure.
    func place(_ setup: CLISetup) throws -> CLIPlace
    /// The tool's arguments and standard input for this call, in the order the tool reads them. Throws ModelFailure.
    func arguments(_ call: CLICall) throws -> CLIArguments
    /// Set over the account's environment (after RunConditions.environment).
    func environment(_ call: CLICall) -> [String: String]
    /// The answer in the tool's output, or why it failed (the raw message; Answerer adds the model and the signal).
    func result(output: String, outFile: String, call: CLICall, end: CLIEnd) -> CLIAnswer
    func streamEvent(_ json: [String: Any], into state: inout StreamState)
    /// The model the finished call says it ran (its log, else its output).
    func reportedModel(_ output: String, events: Bool, ran: CLIRan) -> String?
    /// Pictures the account's own image tool saved since the call started (only these sessions' folders when known).
    func newPictures(_ account: Account, since: Date, sessions: Set<String>?) -> [URL]
    /// A server to run this call instead (Codex's app-server, with progress), decided on the final arguments; nil: the
    /// arguments as they are. Answerer runs it.
    func appServer(_ arguments: [String], call: CLICall) -> CodexAppServer.Plan?
    /// What a turn that may only look (no project work, no full access) tells this AI about commands, when its terminal is
    /// on (`terminal`); "": it is told not to run any (the chat's own line).
    func promptNotes(terminal: Bool) -> String
    /// Whether this call keeps no transcript (its `--no-session-persistence` / `--ephemeral` stays on the command line):
    /// ModelHub fails an ephemeral request otherwise. `watched`: the caller shows progress; `session`: a CLI session goes on.
    func unlogged(watched: Bool, run: RunConditions, session: Bool) -> Bool

    /// The model and the thinking level on the finished command line (after the workspace and stdin rewriting, which rely
    /// on positions). CloudModels.apply and CloudEffort.apply check the name and the level first.
    func withModel(_ arguments: [String], model: String) -> [String]
    func withEffort(_ arguments: [String], level: String, model: String?) -> [String]
    /// The thinking levels this account's model takes, lowest first (CloudEffort.levels); `model`: the call's, nil on Auto.
    func effortLevels(_ account: Account, model: String?) -> [String]
    /// Its level names, lowest first, and whether a saved name is one of its levels.
    var effortOrder: [String] { get }
    func takes(effort level: String) -> Bool
    /// The models it offers by name without a catalog (ProviderTraits.catalog `.fixed`), else [].
    var fixedModels: [CloudModels.Choice] { get }
    /// The model its JSON events name (`events`; plain output is the answer itself, which may hold any JSON).
    func outputModel(_ output: String, events: Bool) -> String?
    /// The one session (Codex thread, agy conversation) one process's output named, else nil (without reading it when
    /// the tool names none of its own).
    func session(_ output: String) -> String?
    /// Sends its reply as text pieces while it writes it (Answerer.stream); else it answers whole.
    var streamsText: Bool { get }
    /// Whether Eye can send the screen to this model of it.
    func readsScreen(model: String) -> Bool
    /// Its small quick model and level for a short side call (CloudPick.best), from the account's list; nil: not now.
    func quickPick(_ models: () -> [String], googleReachable: () -> Bool) -> (model: String?, effort: String?)?
    /// Its session logs as TokenLedger reads them; nil: none.
    var tokenLog: TokenLog? { get }
    /// One JSON line of a call that leaves no log, read for its usage (TokenLedger.recordApp).
    func appUsage(_ json: [String: Any], into usage: inout CLIUsage)
}

/// One call as askOnce reads it once: what is asked, under which rules, and the steps Answerer keeps for itself.
struct CLICall {
    var prompt: String
    var images: [URL]
    var web: Bool                    // asked and allowed (the account's web rule)
    var searchOnly: Bool             // web, search only (RunConditions.searchOnly with web)
    var session: NativeSessionCall?
    var run: RunConditions
    var model: String?
    var effort: String?
    var timeout: TimeInterval
    var chatDir: String
    var outFile: String              // where a tool that writes its answer to a file puts it (Codex -o)
    var permissions: Permissions
    var watched: Bool                // the caller shows progress
    var streamed: Bool               // progress, from a provider that streams
    var live: Bool                   // a process is started (not Answerer.launchForTests)
    /// The linked folders and Mac tools, applied by Answerer in the middle of the arguments. Throws ModelFailure.
    var workspace: ([String]) throws -> [String]
    var place = CLIPlace()

    struct Permissions { var terminal: Bool; var web: Bool; var chrome: Bool }
}

/// What `place` decides from: the call before its arguments.
struct CLISetup {
    var images: [URL]
    var session: NativeSessionCall?
    var run: RunConditions
    var chatDirectory: URL
    var screen: URL?                 // the Mac tools' own folder for this call, when it has them
    var permissions: CLICall.Permissions
}

/// The call's own folder and files. Answerer runs it in `directory`, else its own choice (the session's folder, a folder
/// under the linked ones, the chat folder), and removes `removed` when the call ends.
struct CLIPlace {
    var directory: URL? = nil
    var screenInRun = false          // the Mac tools are set up in the run folder (Gemini finds them as its plugin), not their own
    var promptNote = ""              // before the prompt (the copied pictures' paths)
    var arguments: () throws -> [String] = { [] }   // the first of the workspace's arguments, before the folders and Mac tools
    var removed: [URL] = []
}

/// The arguments and what Answerer runs with them.
struct CLIArguments {
    var arguments: [String]
    var input: Data?                 // standard input: the prompt, or stream-json lines
    var channel: SteerChannel?       // the open input: steering, or permission questions
    var asks = false                 // permission questions go to RunConditions.permission
    var unlogged = false             // leaves no session log: its usage is read from the output (TokenLedger.recordApp)
    var askedJSON = false            // JSON asked only for the usage
}

/// How the process ended, for reading its answer.
struct CLIEnd {
    var arguments: [String]
    var stderr: Data
    var status: Int32
    var steer: SteerLink?
    var askedJSON: Bool
}

enum CLIAnswer { case text(String), failed(String) }

/// Where a finished call ran, for finding its own log.
struct CLIRan {
    var account: Account
    var environment: [String: String]
    var since: Date
    var directory: String
}

/// A stream parser's state, kept between events (StreamParser).
struct StreamState {
    var text = ""
    var separate = false
    var lastSent = Date.distantPast
    let every: TimeInterval                // the shortest gap between two text updates
    let report: (AnswerProgress) -> Void
    var agents: [String: ClaudeCLI.Agent] = [:]   // Claude's subagents by their tool use id
}

/// The usage one call printed (TokenLedger.recordApp), filled line by line by its adapter.
struct CLIUsage {
    var counts = TokenCounts()
    var found = false
    var session: String?
    var model: String?
    static func int(_ value: Any?) -> Int { (value as? NSNumber)?.intValue ?? 0 }
}

// Each provider's adapter. Here, not as `Account.Provider.cli`: logic in an extension of AIAccounts' type is against the
// module rules (AGENTS.md, G4).
enum CLIAdapters {
    /// nil: this Mac's models (LocalModel/LocalServer).
    static func adapter(_ provider: Account.Provider) -> CLIAdapter? {
        switch provider {
        case .claude: return ClaudeCLI()
        case .codex: return CodexCLI()
        case .gemini: return GeminiCLI()
        case .ollama: return nil
        }
    }

    /// A process's JSON lines; other lines are skipped.
    static func events(_ output: String) -> [[String: Any]] {
        output.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    /// The one session id the events named (a UUID), else nil: more than one is never this call's.
    static func one(_ ids: [String?]) -> String? {
        let ids = Set(ids.compactMap { $0 })
        guard ids.count == 1, let id = ids.first, UUID(uuidString: id) != nil else { return nil }
        return id
    }
}

// A CLI's own session log, read for the model one call ran (CodexCLI.logged, GeminiCLI.logged).
enum CLILog {
    static func date(_ value: String) -> Date? {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = format.date(from: value) { return date }
        format.formatOptions = [.withInternetDateTime]
        return format.date(from: value)
    }

    static func rows(_ file: URL) -> [[String: Any]]? {
        // Model lookup must not load multi-GB histories. Keep the current tail plus session_meta's first line.
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let limit: UInt64 = 4 * 1024 * 1024
        try? handle.seek(toOffset: 0)
        let head = (try? handle.read(upToCount: 65536)) ?? Data()
        let offset = size > limit ? size - limit : 0
        guard (try? handle.seek(toOffset: offset)) != nil, let data = try? handle.read(upToCount: Int(limit)) else { return nil }
        var lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        if offset > 0 {
            lines.removeFirst() // partial first line
            if let first = String(decoding: head, as: UTF8.self).components(separatedBy: "\n").first { lines.insert(first, at: 0) }
        }
        var rows: [[String: Any]] = []
        for line in lines where !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
            rows.append(row)
        }
        return rows
    }
}

// The pictures an AI's own image tool saved during an answer, for the chat (Pictures.newImages) until ModelHub takes
// the call (A10). `sessions`: only these Codex threads' / agy conversations' folders; nil: every folder changed since `since`.
public enum CLIPictures {
    public static func new(_ account: Account, since: Date, sessions: Set<String>?) -> [URL] {
        CLIAdapters.adapter(account.provider)?.newPictures(account, since: since, sessions: sessions) ?? []
    }
}

// What the chat's prompt tells a provider's AI about commands in a turn that may only look (CLIAdapter.promptNotes);
// "": the chat's own "do not run commands". For the chat (Solo) until ModelHub takes the call (A10).
public enum CLIPrompt {
    public static func notes(_ provider: Account.Provider, terminal: Bool) -> String {
        CLIAdapters.adapter(provider)?.promptNotes(terminal: terminal) ?? ""
    }
}
