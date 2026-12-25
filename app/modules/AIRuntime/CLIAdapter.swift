import Foundation
import AIAccounts

// What one provider's command line tool needs to be known for: its program, its arguments and environment, how its
// output is read, its stream events, the model it says it ran and the pictures it drew. Answerer keeps the rest
// (cancellation, time limit, the process, steering, progress, running Codex's app-server). Claude (A3), Codex (A4) and
// Gemini (A5) are here (docs/MODEL_HUB_PLAN.md M9).
protocol CLIAdapter {
    var binary: String? { get }
    /// What the call makes for itself before its arguments and where it runs (Gemini: its pictures copied into a folder its
    /// prompt names, a folder for its tool rules). Throws Answerer.Failure.
    func place(_ setup: CLISetup) throws -> CLIPlace
    /// The tool's arguments and standard input for this call, in the order the tool reads them. Throws Answerer.Failure.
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
    /// What the prompt tells this AI about its tools.
    func promptNotes(terminal: Bool) -> String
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
    /// The linked folders and Mac tools, applied by Answerer in the middle of the arguments. Throws Answerer.Failure.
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
}

// The pictures an AI's own image tool saved during an answer, for the chat (Pictures.newImages) until ModelHub takes
// the call (A10). `sessions`: only these Codex threads' / agy conversations' folders; nil: every folder changed since `since`.
public enum CLIPictures {
    public static func new(_ account: Account, since: Date, sessions: Set<String>?) -> [URL] {
        CLIAdapters.adapter(account.provider)?.newPictures(account, since: since, sessions: sessions) ?? []
    }
}
