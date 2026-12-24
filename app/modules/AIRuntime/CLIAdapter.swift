import Foundation
import AIAccounts

// What one provider's command line tool needs to be known for: its program, its arguments and environment, how its
// output is read, its stream events, the model it says it ran and the pictures it drew. Answerer keeps the rest
// (cancellation, time limit, the process, steering, progress). Claude is here (A3); Codex and Gemini still answer
// through Answerer's own branches until A4/A5 move them (docs/MODEL_HUB_PLAN.md M9).
protocol CLIAdapter {
    var binary: String? { get }
    /// The tool's arguments and standard input for this call, in the order the tool reads them. Throws Answerer.Failure.
    func arguments(_ call: CLICall) throws -> CLIArguments
    /// Set over the account's environment (after RunConditions.environment).
    func environment(_ call: CLICall) -> [String: String]
    /// The answer in the tool's output, or why it failed (the raw message; Answerer adds the model and the signal).
    func result(output: String, outFile: String, call: CLICall, end: CLIEnd) -> CLIAnswer
    func streamEvent(_ json: [String: Any], into state: inout StreamState)
    func reportedModel(_ output: String, events: Bool) -> String?
    /// Pictures its own image tool saved since the call started (only these sessions' folders when known).
    func newPictures(since: Date, sessions: Set<String>?) -> [URL]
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
    var permissions: Permissions
    var watched: Bool                // the caller shows progress
    var streamed: Bool               // progress, from a provider that streams
    var live: Bool                   // a process is started (not Answerer.launchForTests)
    /// The linked folders and Mac tools, applied by Answerer in the middle of the arguments. Throws Answerer.Failure.
    var workspace: ([String]) throws -> [String]

    struct Permissions { var terminal: Bool; var web: Bool; var chrome: Bool }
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
    /// nil: this Mac's models (LocalModel/LocalServer), and Codex and Gemini until their adapters come (A4/A5).
    static func adapter(_ provider: Account.Provider) -> CLIAdapter? {
        switch provider {
        case .claude: return ClaudeCLI()
        case .codex, .gemini, .ollama: return nil
        }
    }
}
