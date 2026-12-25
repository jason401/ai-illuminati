import Foundation
import AIAccounts
import AILocalization
import AIModels

/// One call to a model: `Answerer.ask`'s arguments as one value. `session` comes from `SessionStore.ask`'s invoke.
/// `ephemeral`: the call keeps no transcript (Eye's screen); a model or call that would keep one fails instead.
/// RunConditions stays AIRuntime's until D1, so this value lives here and moves to AIModels with it.
public struct ModelRequest {
    public var prompt: String
    public var images: [URL]
    public var web: Bool
    public var session: ModelSession?
    public var timeout: TimeInterval
    public var run: RunConditions
    public var ephemeral: Bool
    public init(prompt: String, images: [URL] = [], web: Bool = false, session: ModelSession? = nil, timeout: TimeInterval = 240,
                run: RunConditions = RunConditions(), ephemeral: Bool = false) {
        self.prompt = prompt; self.images = images; self.web = web; self.session = session; self.timeout = timeout
        self.run = run; self.ephemeral = ephemeral
    }
}

/// The CLI session one turn goes on in (NativeSessions), handed from `SessionStore.ask` to the request it invokes.
public struct ModelSession {
    let call: NativeSessionCall
}

/// A chat's CLI sessions for accounts that can keep one (NativeSessions): an app-owned account folder, not Gemini.
public struct SessionStore {
    /// Instructions before this line in a turn's instruction are fixed for the chat; the rest changes per message.
    public static var turnMarker: String { NativeSessions.turnMarker }
    public static func directory(_ room: UUID) -> URL { NativeSessions.directory(room) }
    /// The account pinned as speaker for `provider` in `room` (NativeSessions.pinnedAccount), nil when none is.
    public static func pinnedAccount(_ provider: Account.Provider, room: UUID) -> String? {
        ModelHub.native.pinnedAccount(provider, room: room)
    }
    /// Marks every saved session in `room` invalid so the next turn starts fresh (NativeSessions.reset).
    public static func reset(_ room: UUID) throws { try ModelHub.native.reset(room) }
    /// NativeSessions.ask for any account, including ones without a dedicated session (which get the single fallback note
    /// and `fresh ?? prompt` from NativeSessions rather than duplicating the rule in callers).
    public static func ask(_ account: Account, room: UUID, prompt: String, images: [URL], timeout: TimeInterval,
                           token: RunCancellation, web: Bool, speaker: String, appendContext: Bool = false,
                           fresh: String? = nil, persist: Bool = true,
                           invoke: (String, [URL], ModelSession?) -> Result<String, ModelFailure>,
                           note: (String) -> Void) -> Result<String, ModelFailure> {
        ModelHub.native.ask(account, room: room, prompt: prompt, images: images, timeout: timeout, token: token, web: web,
                            speaker: speaker, appendContext: appendContext, fresh: fresh, persist: persist,
                            invoke: { invoke($0, $1, $2.map(ModelSession.init)) }, note: note)
    }
    let account: Account
    let native: NativeSessions

    /// NativeSessions.ask for this account: the turn goes on in its session, or `invoke` gets the whole prompt (nil session).
    public func ask(room: UUID, prompt: String, images: [URL], timeout: TimeInterval, token: RunCancellation, web: Bool, speaker: String,
                    appendContext: Bool = false, fresh: String? = nil, persist: Bool = true,
                    invoke: (String, [URL], ModelSession?) -> Result<String, ModelFailure>,
                    note: (String) -> Void) -> Result<String, ModelFailure> {
        native.ask(account, room: room, prompt: prompt, images: images, timeout: timeout, token: token, web: web, speaker: speaker,
                   appendContext: appendContext, fresh: fresh, persist: persist,
                   invoke: { invoke($0, $1, $2.map(ModelSession.init)) }, note: note)
    }
}

// Running a model (A10): thin calls over Answerer, LocalChat, ImageEngine, the CLI adapters and NativeSessions, so
// features run models through the hub. Same results as the old paths (testModelHubRun).
extension ModelHub {
    /// Claude in Chrome's tools (`--chrome`); folder rules keep this allow rule when they replace the list.
    public static let chromeTools = Answerer.chromeTools
    /// Tests: the program started as the AI's own tool (a fake CLI) instead of the installed one (Answerer.toolForTests).
    public static var toolForTests: String? { get { Answerer.toolForTests } set { Answerer.toolForTests = newValue } }
    fileprivate static let native = NativeSessions()

    /// The account's chat model answers (Answerer.ask).
    public static func ask(_ account: Account, _ request: ModelRequest, cancel: RunCancellation?,
                           progress: ((RunProgress) -> Void)?) -> Result<String, ModelFailure> {
        if let why = keepsRecord(account, request, watched: progress != nil) { return .failure(.failed(why)) }
        return Answerer.ask(account, prompt: request.prompt, timeout: request.timeout, cancellation: cancel, images: request.images,
                            web: request.web, session: request.session?.call, run: request.run, progress: progress)
    }

    /// The model a pick gave, with its model and effort as they are.
    public static func ask(_ ref: ModelRef, _ request: ModelRequest, cancel: RunCancellation?) -> Result<String, ModelFailure> {
        switch runner(ref, request) {
        case .failure(let why): return .failure(why)
        case .success(let resolved): return ask(resolved.0, resolved.1, cancel: cancel, progress: nil)
        }
    }

    /// Answerer.stream: the reply so far each time the model writes a piece (a model that does not stream answers whole and
    /// `onText` is never called). No web and no session, as Answerer.stream.
    public static func stream(_ ref: ModelRef, _ request: ModelRequest, cancel: RunCancellation?,
                              onText: @escaping (String) -> Void) -> Result<String, ModelFailure> {
        let account: Account, resolved: ModelRequest
        switch runner(ref, request) {
        case .failure(let why): return .failure(why)
        case .success(let run): (account, resolved) = run
        }
        let request = resolved
        // A model that streams is watched (its progress); any other answers whole, unwatched.
        let watched = CLIAdapters.adapter(account.provider)?.streamsText == true
        if let why = keepsRecord(account, request, watched: watched) { return .failure(.failed(why)) }
        return Answerer.stream(account, prompt: request.prompt, timeout: request.timeout, cancellation: cancel, images: request.images,
                               run: request.run, onText: onText)
    }

    /// A chat as real messages for a model on this Mac (LocalChat.encode); turns alternate user and assistant.
    /// `account`: the one that reads it (every model reads the same encoding today).
    public static func encodeChat(system: String, turns: [ModelTurn], user: String, for account: Account) -> String {
        LocalChat.encode(system: system, messages: turns.map { ($0.role, $0.text) }, user: user)
    }

    /// One picture by this Mac's picture model `ref` (ImageEngine.draw with that model). `edit`: the starting picture, for an
    /// edit or a redraw as the prompt says. `progress(step, of)` after each step.
    public static func draw(_ ref: ModelRef, prompt: String, edit: URL?, cancel: RunCancellation,
                            progress: @escaping (Int, Int) -> Void) -> Result<ModelPicture, ModelFailure> {
        let prefix = ModelRecord.Engine.image.rawValue + ":"
        guard case .local(let id) = ref, id.hasPrefix(prefix) else {
            return .failure(.failed(L("이 모델은 이 Mac에서 그림을 그리지 않아요.", "This model does not draw pictures on this Mac.")))
        }
        let repo = String(id.dropFirst(prefix.count))
        guard ImageEngine.installed().contains(where: { $0.repo == repo && $0.supported }) else {
            return .failure(.failed(L("고른 그림 모델이 이 Mac에 없어요.", "The selected picture model is not on this Mac.")))
        }
        return ImageEngine.draw(prompt, repo: repo, source: edit, cancellation: cancel, progress: nil, steps: progress)
    }

    /// Pictures the account's own image tool saved since `since` (its CLI adapter); `sessions`: only these Codex threads' /
    /// agy conversations' folders, nil: every folder changed since then.
    public static func newPictures(_ account: Account, since: Date, sessions: Set<String>?) -> [URL] {
        CLIAdapters.adapter(account.provider)?.newPictures(account, since: since, sessions: sessions) ?? []
    }

    /// The account's CLI sessions; nil when it cannot keep one (NativeSessions.eligible).
    public static func sessions(_ account: Account) -> SessionStore? {
        NativeSessions.eligible(account) ? SessionStore(account: account, native: native) : nil
    }

    /// Claude's whole answer from its stream (ClaudeCLI.wholeAnswer): everything the main conversation wrote for result
    /// events `from`…`to`, not only the text after its last tool call.
    public static func wholeAnswer(_ answer: String, stream: String, from: Int, to: Int) -> String {
        ClaudeCLI.wholeAnswer(answer, stream: stream, from: from, to: to)
    }

    /// web_search by one AI account's own search, isolated (비서 웹 4/8): its prompt is the query and the reply format only (no
    /// name, memory, conversation or board), and `run` gets `searchOnly` (Claude WebSearch alone, Codex's cached index, no
    /// page reads that could carry the query elsewhere). The reply is read back as results (`LocalWeb.aiResults`) and given
    /// in `LocalWeb.search`'s shape, through the same `found`. Failed when the account could not answer (no usage left,
    /// signed out), so the caller can try the next one; a reply without results is "No results". Here, not in LocalWeb,
    /// because it asks a cloud account (local code does not call the cloud, docs/three-part-measure.md "D0 재측정").
    public static func webSearch(_ account: Account, query: String, run: RunConditions,
                                 found: (([(title: String, url: String)]) -> Int)? = nil) -> LocalAgent.Output {
        let query = LocalWeb.flat(query)
        guard !query.isEmpty else { return LocalAgent.Output("web_search needs a query", failed: true) }
        let limit = 8
        var run = run
        run.searchOnly = true
        let prompt = """
        Search the web for: \(query)

        Reply only with up to \(limit) results, most useful first, each as:
        N. title
           URL
           one or two lines on what the page says
        Use only results your search returned, with their real URLs. Nothing else.
        """
        let answer = Answerer.ask(account, prompt: prompt, timeout: 180, web: true, run: run)
        guard case .success(let text) = answer else {
            let why: String
            switch answer { case .failure(.failed(let reason)): why = reason; case .failure(.timedOut): why = "timed out"; default: why = "no tool" }
            return LocalAgent.Output("The AI search failed (\(String(why.prefix(300)))).", failed: true)
        }
        let results = LocalWeb.aiResults(text).prefix(limit)
        guard !results.isEmpty else { return LocalAgent.Output("No results for “\(query)”") }
        let first = found?(results.map { (title: $0.title, url: $0.url) }) ?? 1
        return LocalAgent.Output(results.enumerated().map { index, result in
            "\(index + first). \(result.title.isEmpty ? result.url : result.title)\n   \(result.url)" + (result.snippet.isEmpty ? "" : "\n   " + result.snippet)
        }.joined(separator: "\n\n"))
    }

    /// Whether its CLI asks to run a command outside its own sandbox (Codex's exec approval): once allowed the command
    /// runs as the user, so such a question is asked each time and never remembered.
    public static func asksOutsideSandbox(_ account: Account) -> Bool { account.provider == .codex }

    // The assistant's engines (AssistantApp): a CLI the app can hold to its own tools alone.
    /// Claude (--restricted) and Codex (its user config, rules and MCP servers off) always; Gemini (agy) only on an account
    /// whose terminal and web are off (Answerer then blocks both by hook); this Mac's models never. `listed`: the engines
    /// list also leaves out a Codex that is not installed (a run finds that out itself).
    public static func assistantEngine(_ account: Account, listed: Bool = false) -> Bool {
        switch account.provider {
        case .claude: return true
        case .codex: return !listed || CodexUsage.binary != nil
        case .gemini: return AICapabilities.rule(account, .terminal) == .off && AICapabilities.rule(account, .web) == .off
        case .ollama: return false
        }
    }
    /// An assistant run's Mac tool arguments before the tool link adds its own: Codex leaves the user's config and rules out.
    public static func assistantArguments(_ account: Account, _ arguments: [String]) -> [String] {
        var scoped = arguments
        if account.provider == .codex, let command = scoped.firstIndex(of: "exec") {
            scoped.insert(contentsOf: ["--ignore-user-config", "--ignore-rules"], at: command + 1)
        }
        return scoped
    }
    /// What an assistant run puts before its CLI's own arguments; nil: nothing. Codex: the user's MCP servers off (`mcpOff`,
    /// AIIntegrations' CodexMCP), no approvals, no web search, sub-agents, apps or login shell.
    public static func assistantPrefix(_ account: Account, mcpOff: () -> [String]) -> [String]? {
        guard account.provider == .codex else { return nil }
        return mcpOff() + ["-a", "never", "-c", "web_search=\"disabled\"",
            "-c", "features.multi_agent=false", "-c", "features.apps=false", "-c", "features.unified_exec=false",
            "-c", "features.shell_snapshot=false",
            "-c", "allow_login_shell=false"]
    }
    /// Extra CLI arguments before the tool's own to keep a one-shot call to a single reply (no shell, no web search even
    /// when the account's AI Settings turn them on; Codex needs both disabled explicitly).
    public static func plainPrefix(_ account: Account) -> [String] {
        account.provider == .codex ? ["-c", "features.shell_tool=false", "-c", "web_search=\"disabled\""] : []
    }
    /// Writes a temporary image (`0600`) inside a private (`0700`) folder under the runtime's chat directory for a single
    /// ephemeral call (`ModelRequest.images`) and removes both when `body` returns.
    public static func withTemporaryImage<T>(_ data: Data, prefix: String = "eye", name: String = "screen.png",
                                             _ body: (URL) throws -> T) throws -> T {
        let folder = URL(fileURLWithPath: Answerer.chatDir).appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return try body(file)
    }

    // MARK: Inside

    /// The account a reference runs on and the request with its model and effort: a cloud account of the menu's list, or
    /// this Mac's local AI with that model.
    static func runner(_ ref: ModelRef, _ request: ModelRequest) -> Result<(Account, ModelRequest), ModelFailure> {
        var request = request
        switch ref {
        case .cloud(let id, let model, let effort):
            guard let account = account(id) else { return .failure(.failed(L("계정이 없어요 (삭제됨)", "The account is gone"))) }
            request.run = request.run.picking(model: model, effort: effort)
            return .success((account, request))
        case .local(let id):
            guard Illuminati.spec(id: id) != nil else {
                return .failure(.failed(L("고른 로컬 모델을 쓸 수 없어요", "The selected local model is unavailable")))
            }
            request.run = request.run.picking(model: id, effort: nil)
            return .success((Illuminati.account, request))
        }
    }

    /// Why an ephemeral request cannot run as asked (the model or this call keeps a transcript); nil: it can, or it was
    /// not asked. It fails instead of answering with a record kept.
    static func keepsRecord(_ account: Account, _ request: ModelRequest, watched: Bool) -> String? {
        guard request.ephemeral else { return nil }
        let unlogged = account.provider.traits.ephemeral
            && CLIAdapters.adapter(account.provider)?.unlogged(watched: watched, run: request.run, session: request.session != nil) == true
        return unlogged ? nil : L("이 모델은 기록을 남기지 않고 답할 수 없어요.", "This model cannot answer without keeping a record.")
    }
}
