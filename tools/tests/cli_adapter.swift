import Foundation
import AIAccounts
import AIModels
@testable import AIRuntime

// What a launch is written down as, the same for every provider's golden file: test paths and ids made per call
// replaced, JSON with its keys sorted, only the environment that differs from the account's.
struct CLICapture {
    static let sessionID = "11111111-2222-3333-4444-555555555555"
    let root: URL
    let home = AccountStore.home
    var testRun: String { (home as NSString).deletingLastPathComponent }

    func clean(_ text: String) -> String {
        var text = text
        for (path, name) in [(root.path, "$ROOT"), (home, "$TEST_HOME"), (testRun, "$TEST_RUN")] where !path.isEmpty && path != "/" {
            text = text.replacingOccurrences(of: path, with: name).replacingOccurrences(of: path.replacingOccurrences(of: "/", with: "\\/"), with: name)
        }
        // The session id the test gives stays visible (a wrong id must not pass); ids made per call become <uuid>.
        return text.replacingOccurrences(of: Self.sessionID, with: "<session>")
            .replacingOccurrences(of: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}", with: "<uuid>", options: .regularExpression)
    }
    static func line(_ value: String) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: [value], options: [.withoutEscapingSlashes]), encoding: .utf8)!.dropFirst().dropLast().description
    }
    // JSON (Claude's --mcp-config, the stdin lines) with its keys sorted: dictionary order changes every run.
    static func sorted(_ text: String) -> String {
        guard text.hasPrefix("{"), let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return text }
        return String(data: data, encoding: .utf8)!
    }
    func describe(_ launch: Answerer.Launch, _ account: Account) -> String {
        let base = account.environment
        var out = "exec: " + (launch.executable == launch.cli ? "<cli>" : clean(launch.executable)) + "\n"
        for argument in launch.arguments { out += "arg: " + Self.line(argument == launch.cli ? "<cli>" : clean(Self.sorted(argument))) + "\n" }
        out += "dir: " + clean(launch.directory.path) + "\n"
        out += "group: \(launch.processGroup)\n"
        for key in Set(base.keys).union(launch.environment.keys).sorted() where base[key] != launch.environment[key] {
            guard let value = launch.environment[key] else { out += "env-: \(key)\n"; continue }
            out += "env+: \(key)=" + Self.line(clean(value)) + "\n"
        }
        for input in String(decoding: launch.input ?? Data(), as: UTF8.self).split(separator: "\n") { out += "in: " + Self.line(clean(Self.sorted(String(input)))) + "\n" }
        return out
    }
}

// What Claude's command line tool is started with (arguments, environment, standard input, folder), for one
// Answerer.ask per combination of the call (session or not, web, search only, pictures, model and thinking,
// permission questions, progress, folders, Mac tools, prefix, wrapper), compared with claude_cli.golden.
// The golden file was written with Answerer's own Claude branch before ClaudeCLI (A3) took it over: the same launches
// before and after the move. Nothing is started (Answerer.launchForTests), except the steering call: steering needs a
// real process, so a fake claude writes down what it was given.
// Write a new golden file only on purpose: AI_ILLUMINATI_WRITE_CLI_GOLDEN=<path> (then compare the diff by hand).
func claudeCLICapture() -> String {
    let home = AccountStore.home
    let fm = FileManager.default
    let root = URL(fileURLWithPath: home).appendingPathComponent("cli-adapter")
    try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    // A 1×1 PNG: the picture's bytes go to Claude's standard input as base64.
    let picture = root.appendingPathComponent("dot.png")
    try! Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==")!.write(to: picture)
    let claude = Account(id: "cli-claude", provider: .claude, name: "Claude", dir: home + "/cli-claude")
    let chrome = Account(id: "cli-claude-chrome", provider: .claude, name: "Claude", dir: home + "/cli-claude-chrome")
    let noWeb = Account(id: "cli-claude-noweb", provider: .claude, name: "Claude", dir: home + "/cli-claude-noweb")
    // What AIs can use is app-wide (AICapabilities): each case sets what its fixture account stood for, Mac tools off as before.
    func follow(_ account: Account) {
        AICapabilities.set(account == chrome ? .on : .off, .chrome)
        for c in [AICapability.web, .terminal] { AICapabilities.set(account == noWeb ? .off : .on, c) }
        for c in [AICapability.screen, .input, .apps] { AICapabilities.set(.off, c) }
    }
    follow(claude)
    let saved = ProcessInfo.processInfo.environment["CLAUDE_CODE_FORWARD_SUBAGENT_TEXT"]
    unsetenv("CLAUDE_CODE_FORWARD_SUBAGENT_TEXT")
    defer {
        Answerer.launchForTests = nil; Answerer.toolForTests = nil
        if let saved { setenv("CLAUDE_CODE_FORWARD_SUBAGENT_TEXT", saved, 1) }
    }

    let sessionID = CLICapture.sessionID
    let capture = CLICapture(root: root)
    func line(_ value: String) -> String { CLICapture.line(value) }
    func clean(_ text: String) -> String { capture.clean(text) }
    func sorted(_ text: String) -> String { CLICapture.sorted(text) }
    func describe(_ launch: Answerer.Launch, _ account: Account) -> String { capture.describe(launch, account) }

    struct Case {
        var name: String
        var account: Account
        var web = false
        var images: [URL] = []
        var session: (resume: Bool, system: String?)? = nil
        var progress = false
        var stream = false
        var change: (inout RunConditions) -> Void = { _ in }
    }
    let folder = root.appendingPathComponent("linked")
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    func folders(_ extra: [String] = []) -> RunConditions.Folders {
        RunConditions.Folders(directory: folder, arguments: { arguments, run, web in arguments + ["--add-dir", folder.path, "--run-in", run.lastPathComponent.hasPrefix("stateless-") ? "stateless" : run.path, "--web", "\(web)"] + extra },
                              read: { _, _, _ in ("", []) })
    }
    let permission: (NativePermission) -> NativeVerdict = { _ in .allow }
    let cases: [Case] = [
        Case(name: "plain", account: claude),
        Case(name: "web", account: claude, web: true),
        Case(name: "search-only", account: claude, web: true) { $0.searchOnly = true },
        Case(name: "search-only-no-web", account: claude) { $0.searchOnly = true },
        Case(name: "web-rule-off", account: noWeb, web: true),
        Case(name: "search-only-web-rule-off", account: noWeb, web: true) { $0.searchOnly = true },
        Case(name: "progress", account: claude, progress: true),
        Case(name: "progress-web", account: claude, web: true, progress: true),
        Case(name: "progress-chrome", account: chrome, progress: true),
        Case(name: "progress-chrome-web", account: chrome, web: true, progress: true),
        Case(name: "progress-chrome-search-only", account: chrome, web: true, progress: true) { $0.searchOnly = true },
        Case(name: "chrome-no-progress", account: chrome, web: true),
        Case(name: "stream-chrome", account: chrome, stream: true),
        Case(name: "session-new", account: claude, session: (false, nil)),
        Case(name: "session-new-system", account: claude, session: (false, "Be brief.")),
        Case(name: "session-resume-system-progress", account: claude, web: true, session: (true, "Be brief."), progress: true),
        Case(name: "images", account: claude, images: [picture]),
        Case(name: "images-two-progress", account: claude, images: [picture, picture], progress: true),
        Case(name: "images-session-progress", account: claude, images: [picture], session: (true, nil), progress: true),
        Case(name: "model-effort", account: claude) { $0 = $0.picking(model: "sonnet", effort: "low") },
        Case(name: "model-effort-session", account: claude, session: (false, nil), progress: true) { $0 = $0.picking(model: "opus", effort: "max") },
        Case(name: "think-hard", account: claude) { $0 = $0.thinkingHard() },
        Case(name: "think-harder-progress", account: claude, progress: true) { $0 = $0.thinkingHarder() },
        Case(name: "permission", account: claude, progress: true) { $0.permission = permission },
        Case(name: "permission-session", account: claude, session: (false, "Be brief."), progress: true) { $0.permission = permission },
        Case(name: "permission-images", account: claude, images: [picture], progress: true) { $0.permission = permission },
        Case(name: "permission-no-progress", account: claude, session: (false, nil)) { $0.permission = permission },
        Case(name: "permission-own-mode", account: claude, session: (false, nil), progress: true) {
            $0.permission = permission; $0.folders = folders(["--permission-mode", "bypassPermissions"])
        },
        Case(name: "folders", account: claude, web: true) { $0.folders = folders() },
        Case(name: "folders-session-progress", account: claude, session: (true, "Be brief."), progress: true) { $0.folders = folders() },
        Case(name: "screen", account: claude, progress: true) {
            $0.screenTools = .init(arguments: { arguments, dir in arguments + ["--screen", dir.lastPathComponent.hasPrefix("screen-") ? "screen" : dir.path] }, finish: {})
        },
        Case(name: "screen-folders", account: claude, progress: true) {
            $0.folders = folders()
            $0.screenTools = .init(arguments: { arguments, dir in arguments + ["--screen", dir.lastPathComponent.hasPrefix("screen-") ? "screen" : dir.path] }, finish: {})
        },
        Case(name: "screen-finish-only", account: claude) { $0.screenTools = .init(finish: {}) },
        Case(name: "prefix", account: claude) { $0.prefix = ["--debug"] },
        Case(name: "prefix-images", account: claude, images: [picture]) { $0.prefix = ["--debug"] },
        Case(name: "wrapper-group-environment", account: claude, session: (false, nil)) {
            $0.wrapper = ["/usr/bin/env", "-i"]; $0.processGroup = true
            $0.environment = { var e = $0; e["CLI_ADAPTER_TEST"] = "1"; return e }
        },
    ]
    // A fixed program for the tool: without Claude installed, Answerer's stand-in "<cli>" would become a path of the
    // working folder and no longer match.
    Answerer.toolForTests = "/fixed/claude"
    var out = ""
    for c in cases {
        follow(c.account)
        var run = RunConditions()
        c.change(&run)
        var launches: [Answerer.Launch] = []
        Answerer.launchForTests = { launch in launches.append(launch); return .success("captured") }
        let session = c.session.map { NativeSessionCall(id: sessionID, resume: $0.resume, directory: root, system: $0.system) }
        let result: Result<String, ModelFailure>
        if c.stream {
            result = Answerer.stream(c.account, prompt: "Say hi.", timeout: 60, images: c.images, run: run) { _ in }
        } else {
            result = Answerer.ask(c.account, prompt: "Say hi.", timeout: 60, images: c.images, web: c.web, session: session, run: run,
                                  progress: c.progress ? { _ in } : nil)
        }
        out += "== \(c.name)\n"
        switch result {
        case .success(let text): out += "result: \(text)\n"
        case .failure(let failure): out += "result: failure \(failure)\n"
        }
        for launch in launches { out += describe(launch, c.account) }
    }
    Answerer.launchForTests = nil; Answerer.toolForTests = nil

    // Steering: a real process (the input stays open while it answers), so a fake claude writes down its arguments,
    // the Claude variables of its environment and its first input line, and answers.
    let fake = root.appendingPathComponent("fake")
    try? fm.removeItem(at: fake)
    try! fm.createDirectory(at: fake, withIntermediateDirectories: true)
    try! #"""
    import json, os, sys
    D, args = sys.argv[1], sys.argv[2:]
    first = sys.stdin.readline()
    env = {k: v for k, v in os.environ.items() if k.startswith('CLAUDE_CODE_')}
    json.dump({'args': args, 'env': env, 'input': first}, open(os.path.join(D, 'call.json'), 'w'))
    print(json.dumps({'type': 'result', 'is_error': False, 'result': 'steered', 'session_id': ''}), flush=True)
    """#.write(to: fake.appendingPathComponent("fake.py"), atomically: true, encoding: .utf8)
    let script = fake.appendingPathComponent("claude")
    try! "#!/bin/sh\nexec /usr/bin/python3 -I '\(fake.path)/fake.py' '\(fake.path)' \"$@\"\n".write(to: script, atomically: true, encoding: .utf8)
    try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    Answerer.toolForTests = script.path
    for (name, images, session) in [("steering", [URL](), false), ("steering-images-session", [picture], true)] {
        try? fm.removeItem(at: fake.appendingPathComponent("call.json"))
        var run = RunConditions()
        run.steering = SteerChannel()
        let call = session ? NativeSessionCall(id: sessionID, resume: false, directory: root) : nil
        let result = Answerer.ask(claude, prompt: "Say hi.", timeout: 60, images: images, session: call, run: run) { _ in }
        out += "== \(name)\n"
        switch result {
        case .success(let text): out += "result: \(text)\n"
        case .failure(let failure): out += "result: failure \(failure)\n"
        }
        guard let data = try? Data(contentsOf: fake.appendingPathComponent("call.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { out += "call: none\n"; continue }
        for argument in object["args"] as? [String] ?? [] { out += "arg: " + line(clean(sorted(argument))) + "\n" }
        for (key, value) in (object["env"] as? [String: String] ?? [:]).sorted(by: { $0.key < $1.key }) { out += "env+: \(key)=" + line(value) + "\n" }
        out += "in: " + line(clean(sorted((object["input"] as? String ?? "").trimmingCharacters(in: .newlines)))) + "\n"
    }
    Answerer.toolForTests = nil
    return out
}

func testClaudeCLI() {
    testClaudeScreenProcess()
    let captured = claudeCLICapture()
    if let path = ProcessInfo.processInfo.environment["AI_ILLUMINATI_WRITE_CLI_GOLDEN"] {
        try! captured.write(toFile: path, atomically: true, encoding: .utf8)
        print("wrote \(path)")
    }
    let golden = (try? String(contentsOfFile: "tools/tests/claude_cli.golden", encoding: .utf8)) ?? "(missing)"
    let mine = captured.components(separatedBy: "\n"), theirs = golden.components(separatedBy: "\n")
    if mine != theirs {
        let first = zip(mine, theirs).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(mine.count, theirs.count)
        expect(false, "Claude launches differ from claude_cli.golden at line \(first + 1): got \(mine.indices.contains(first) ? mine[first] : "(end)") / golden \(theirs.indices.contains(first) ? theirs[first] : "(end)")")
    }
    // The adapter's parts that start empty for Claude (A4/A5 fill them for Codex and Gemini).
    guard let cli = CLIAdapters.adapter(.claude) else { return expect(false, "Claude has a CLI adapter") }
    expect(CLIAdapters.adapter(.ollama) == nil, "this Mac's models have no CLI adapter")
    let claude = Account(id: "cli-claude", provider: .claude, name: "Claude", dir: AccountStore.home + "/cli-claude")
    expect(cli.newPictures(claude, since: .distantPast, sessions: nil).isEmpty, "Claude finds no pictures of its own")
    // A6: the look-only line Solo used to choose by provider (Solo.composeInstruction) is Claude's own prompt note.
    expect(cli.promptNotes(terminal: true) == "Run commands only to look (ls, grep, rg) when you have a shell; do not change files with them."
           && cli.promptNotes(terminal: false).isEmpty && CLIPrompt.notes(.claude, terminal: true) == cli.promptNotes(terminal: true)
           && CLIPrompt.notes(.codex, terminal: true).isEmpty && CLIPrompt.notes(.gemini, terminal: true).isEmpty && CLIPrompt.notes(.ollama, terminal: true).isEmpty,
           "Claude may look with commands in a look-only turn; the others are told not to run any")
    expect(cli.appServer(["exec", "-"], call: CLICall(prompt: "", images: [], web: false, searchOnly: false, session: nil, run: RunConditions(), model: nil,
                                                    effort: nil, timeout: 60, chatDir: "/tmp", outFile: "/tmp/out", permissions: .init(terminal: true, web: true, chrome: false),
                                                    watched: true, streamed: true, live: false, workspace: { $0 })) == nil,
           "Claude runs no server")
}

// What Codex's command line tool is started with, for one Answerer.ask per combination of the call (web and search
// rules, terminal rule, session new or resumed, pictures, model and thinking, progress = app-server, its approval
// policy, folders, Mac tools, prefix, wrapper), compared with codex_cli.golden. Written with Answerer's own Codex branch
// before CodexCLI (A4) took it over. Then what Codex's events report while it answers (StreamParser) and what a fake
// codex's answer becomes (its -o file, or why it failed).
// Write a new golden file only on purpose: AI_ILLUMINATI_WRITE_CODEX_GOLDEN=<path> (then compare the diff by hand).
func codexCLICapture() -> String {
    let home = AccountStore.home
    let fm = FileManager.default
    let root = URL(fileURLWithPath: home).appendingPathComponent("cli-adapter-codex")
    try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    let picture = root.appendingPathComponent("dot.png")
    try! Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==")!.write(to: picture)
    let codex = Account(id: "cli-codex", provider: .codex, name: "ChatGPT", dir: home + "/cli-codex")
    let noWeb = Account(id: "cli-codex-noweb", provider: .codex, name: "ChatGPT", dir: home + "/cli-codex-noweb")
    let noTerminal = Account(id: "cli-codex-noterminal", provider: .codex, name: "ChatGPT", dir: home + "/cli-codex-noterminal")
    // What AIs can use is app-wide (AICapabilities): each case sets what its fixture account stood for, Mac tools off as before.
    func follow(_ account: Account) {
        AICapabilities.set(account == noWeb ? .off : .on, .web); AICapabilities.set([noWeb, noTerminal].contains(account) ? .off : .on, .terminal)
        for c in [AICapability.screen, .input, .apps] { AICapabilities.set(.off, c) }
    }
    follow(codex)
    defer { Answerer.launchForTests = nil; Answerer.toolForTests = nil }
    let sessionID = CLICapture.sessionID
    let capture = CLICapture(root: root)

    struct Case {
        var name: String
        var account: Account
        var web = false
        var images: [URL] = []
        var session: (resume: Bool, system: String?)? = nil
        var progress = false
        var change: (inout RunConditions) -> Void = { _ in }
    }
    let folder = root.appendingPathComponent("linked")
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    // Before the prompt (Codex's last argument becomes "-"), where a real setup's options go, so they stay to be compared.
    func beforePrompt(_ arguments: [String], _ added: [String]) -> [String] { arguments.dropLast() + added + arguments.suffix(1) }
    func folders(_ extra: [String] = []) -> RunConditions.Folders {
        RunConditions.Folders(directory: folder, arguments: { arguments, run, web in beforePrompt(arguments, ["--add-dir", folder.path, "--run-in", run.lastPathComponent.hasPrefix("stateless-") ? "stateless" : run.path, "--web", "\(web)"] + extra) },
                              read: { _, _, _ in ("", []) })
    }
    let screen = RunConditions.ScreenTools(arguments: { arguments, dir in beforePrompt(arguments, ["--screen", dir.lastPathComponent.hasPrefix("screen-") ? "screen" : dir.path]) }, finish: {})
    let permission: (NativePermission) -> NativeVerdict = { _ in .allow }
    let cases: [Case] = [
        Case(name: "plain", account: codex),
        Case(name: "web", account: codex, web: true),
        Case(name: "search-only", account: codex, web: true) { $0.searchOnly = true },
        Case(name: "search-only-no-web", account: codex) { $0.searchOnly = true },
        Case(name: "web-rule-off", account: noWeb, web: true),
        Case(name: "search-only-web-rule-off", account: noWeb, web: true) { $0.searchOnly = true },
        Case(name: "terminal-rule-off", account: noTerminal, web: true),
        Case(name: "progress", account: codex, progress: true),
        Case(name: "progress-web", account: codex, web: true, progress: true),
        Case(name: "progress-search-only", account: codex, web: true, progress: true) { $0.searchOnly = true },
        Case(name: "progress-web-rule-off", account: noWeb, web: true, progress: true),
        Case(name: "progress-permission", account: codex, progress: true) { $0.permission = permission },
        Case(name: "progress-permission-no-policy", account: codex, progress: true) { $0.permission = permission; $0.codexApprovalPolicyForRequests = nil },
        Case(name: "progress-permission-own-policy", account: codex, progress: true) { $0.permission = permission; $0.codexApprovalPolicyForRequests = "untrusted" },
        Case(name: "session-new", account: codex, session: (false, nil)),
        Case(name: "session-new-system", account: codex, session: (false, "Be \"brief\".\nNo / slashes.")),
        Case(name: "session-new-web", account: codex, web: true, session: (false, nil)),
        Case(name: "session-search-only", account: codex, web: true, session: (true, nil)) { $0.searchOnly = true },
        Case(name: "session-resume-system-progress", account: codex, web: true, session: (true, "Be brief."), progress: true),
        Case(name: "session-resume-permission", account: codex, session: (true, nil), progress: true) { $0.permission = permission },
        Case(name: "images", account: codex, images: [picture]),
        Case(name: "images-two-progress", account: codex, images: [picture, picture], progress: true),
        Case(name: "images-session", account: codex, images: [picture], session: (true, nil)),
        Case(name: "images-session-progress", account: codex, images: [picture], session: (false, "Be brief."), progress: true),
        Case(name: "model-effort", account: codex) { $0 = $0.picking(model: "gpt-5.5", effort: "low") },
        Case(name: "model-effort-session-progress", account: codex, session: (false, nil), progress: true) { $0 = $0.picking(model: "gpt-5.5-mini", effort: "xhigh") },
        Case(name: "think-hard", account: codex) { $0 = $0.thinkingHard() },
        Case(name: "think-harder-progress", account: codex, progress: true) { $0 = $0.thinkingHarder() },
        Case(name: "folders", account: codex, web: true) { $0.folders = folders() },
        Case(name: "folders-progress", account: codex, progress: true) { $0.folders = folders(["-c", "sandbox_mode=\"workspace-write\""]) },
        Case(name: "folders-session-progress", account: codex, session: (true, "Be brief."), progress: true) { $0.folders = folders() },
        Case(name: "folders-unknown-flag-progress", account: codex, progress: true) { $0.folders = folders(["--unknown"]) },
        Case(name: "screen", account: codex) { $0.screenTools = screen },
        Case(name: "screen-progress", account: codex, progress: true) { $0.screenTools = screen },
        Case(name: "screen-folders-progress", account: codex, progress: true) { $0.folders = folders(); $0.screenTools = screen },
        Case(name: "screen-finish-only", account: codex) { $0.screenTools = .init(finish: {}) },
        Case(name: "screen-finish-only-progress", account: codex, progress: true) { $0.screenTools = .init(finish: {}) },
        Case(name: "prefix", account: codex) { $0.prefix = ["-c", "model_reasoning_summary=\"none\""] },
        Case(name: "prefix-images-progress", account: codex, images: [picture], progress: true) { $0.prefix = ["--search"] },
        Case(name: "wrapper-group-environment", account: codex, session: (false, nil)) {
            $0.wrapper = ["/usr/bin/env", "-i"]; $0.processGroup = true
            $0.environment = { var e = $0; e["CLI_ADAPTER_TEST"] = "1"; return e }
        },
    ]
    Answerer.toolForTests = "/fixed/codex"
    var out = ""
    for c in cases {
        follow(c.account)
        var run = RunConditions()
        c.change(&run)
        var launches: [Answerer.Launch] = []
        Answerer.launchForTests = { launch in launches.append(launch); return .success("captured") }
        let session = c.session.map { NativeSessionCall(id: sessionID, resume: $0.resume, directory: root, system: $0.system) }
        let result = Answerer.ask(c.account, prompt: "Say hi.", timeout: 60, images: c.images, web: c.web, session: session, run: run,
                                  progress: c.progress ? { _ in } : nil)
        out += "== \(c.name)\n"
        switch result {
        case .success(let text): out += "result: \(text)\n"
        case .failure(let failure): out += "result: failure \(failure)\n"
        }
        for launch in launches { out += capture.describe(launch, c.account) }
    }
    Answerer.launchForTests = nil; Answerer.toolForTests = nil

    // Codex's events as they arrive: finished messages are the text, started steps the activity; the rest says nothing.
    out += "== events\n"
    var reports: [String] = []
    let parser = StreamParser(provider: .codex, every: 0) { update in
        switch update {
        case .text(let text): reports.append("text: " + text)
        case .activity(let text): reports.append("activity: " + text)
        default: reports.append("other")
        }
    }
    let events: [[String: Any]] = [
        ["type": "thread.started", "thread_id": sessionID],
        ["type": "item.started", "item": ["type": "command_execution", "command": "ls"]],
        ["type": "item.started", "item": ["type": "mcp_tool_call", "tool": "read_file"]],
        ["type": "item.started", "item": ["type": "mcp_tool_call"]],
        ["type": "item.started", "item": ["type": "web_search"]],
        ["type": "item.started", "item": ["type": "file_change"]],
        ["type": "item.started", "item": ["type": "reasoning"]],
        ["type": "item.completed", "item": ["type": "command_execution"]],
        ["type": "item.completed", "item": ["type": "agent_message", "text": "First."]],
        ["type": "item.updated", "item": ["type": "agent_message", "text": "Not yet."]],
        ["type": "item.completed", "item": ["type": "agent_message", "text": "Second."]],
        ["type": "item.completed", "item": ["text": "no type"]],
        ["type": "turn.completed", "usage": ["input_tokens": 1]],
        ["type": "error", "message": "config warning"],
    ]
    for event in events { parser.feed(try! JSONSerialization.data(withJSONObject: event, options: [.sortedKeys]) + Data("\n".utf8)) }
    parser.feed(Data("not json\n".utf8))
    for report in reports { out += "report: " + CLICapture.line(report) + "\n" }

    // A fake codex (no progress: exec) that writes its answer to -o, prints its events and ends as FAKE_END says.
    let fake = root.appendingPathComponent("fake")
    try? fm.removeItem(at: fake)
    try! fm.createDirectory(at: fake, withIntermediateDirectories: true)
    try! #"""
    import json, os, sys
    args, mode = sys.argv[1:], os.environ.get('FAKE_END', 'file')
    sys.stdin.read()
    print(json.dumps({'type': 'thread.started', 'thread_id': '11111111-2222-3333-4444-555555555555'}), flush=True)
    print(json.dumps({'type': 'item.completed', 'item': {'type': 'agent_message', 'text': 'from events'}}), flush=True)
    if mode in ('file', 'file-fails') and '-o' in args:
        open(args[args.index('-o') + 1], 'w').write('  from the file  \n')
    if mode in ('fails', 'file-fails'):
        sys.stderr.write('codex broke\n'); sys.exit(3)
    """#.write(to: fake.appendingPathComponent("fake.py"), atomically: true, encoding: .utf8)
    let script = fake.appendingPathComponent("codex")
    try! "#!/bin/sh\nexec /usr/bin/python3 -I '\(fake.path)/fake.py' \"$@\"\n".write(to: script, atomically: true, encoding: .utf8)
    try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    Answerer.toolForTests = script.path
    for (name, end, session) in [("answer-file", "file", false), ("answer-no-file", "none", false), ("answer-fails", "fails", false),
                                 ("answer-file-fails", "file-fails", false), ("answer-session", "file", true)] {
        var run = RunConditions()
        run.environment = { var e = $0; e["FAKE_END"] = end; return e }
        let call = session ? NativeSessionCall(id: sessionID, resume: false, directory: root) : nil
        let result = Answerer.ask(codex, prompt: "Say hi.", timeout: 60, session: call, run: run)
        out += "== \(name)\n"
        switch result {
        case .success(let text): out += "result: " + CLICapture.line(text) + "\n"
        case .failure(let failure): out += "result: failure " + CLICapture.line(capture.clean("\(failure)")) + "\n"
        }
    }
    Answerer.toolForTests = nil
    return out
}

func testCodexCLI() {
    let captured = codexCLICapture()
    if let path = ProcessInfo.processInfo.environment["AI_ILLUMINATI_WRITE_CODEX_GOLDEN"] {
        try! captured.write(toFile: path, atomically: true, encoding: .utf8)
        print("wrote \(path)")
    }
    let golden = (try? String(contentsOfFile: "tools/tests/codex_cli.golden", encoding: .utf8)) ?? "(missing)"
    let mine = captured.components(separatedBy: "\n"), theirs = golden.components(separatedBy: "\n")
    if mine != theirs {
        let first = zip(mine, theirs).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(mine.count, theirs.count)
        expect(false, "Codex launches differ from codex_cli.golden at line \(first + 1): got \(mine.indices.contains(first) ? mine[first] : "(end)") / golden \(theirs.indices.contains(first) ? theirs[first] : "(end)")")
    }
    // Its image tool's files: generated_images/<thread>/…, pictures only, changed since the call began (2 s early), oldest first.
    guard let cli = CLIAdapters.adapter(.codex) else { return expect(false, "Codex has a CLI adapter") }
    let painter = Account(id: "cli-codex-painter", provider: .codex, name: "ChatGPT", dir: AccountStore.home + "/cli-codex-painter")
    let images = URL(fileURLWithPath: painter.codexHome).appendingPathComponent("generated_images")
    let fm = FileManager.default
    let began = Date()
    func put(_ path: String, _ age: TimeInterval) {
        let url = images.appendingPathComponent(path)
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data([1]).write(to: url)
        try! fm.setAttributes([.modificationDate: began.addingTimeInterval(-age)], ofItemAtPath: url.path)
    }
    put("thread-a/new.png", 0); put("thread-a/older.JPG", 1); put("thread-a/notes.txt", 0); put("thread-a/old.png", 60)
    put("thread-b/deep/other.webp", 0)
    // The folder walk may name the files through /private (the test home is a temporary folder): compare resolved paths.
    let base = images.resolvingSymlinksInPath().path + "/"
    let names = { (urls: [URL]) in urls.map { $0.resolvingSymlinksInPath().path.replacingOccurrences(of: base, with: "") } }
    expect(names(cli.newPictures(painter, since: began, sessions: ["thread-a"])) == ["thread-a/older.JPG", "thread-a/new.png"]
           && Set(names(cli.newPictures(painter, since: began, sessions: nil))) == ["thread-a/older.JPG", "thread-a/new.png", "thread-b/deep/other.webp"]
           && names(cli.newPictures(painter, since: began, sessions: ["thread-c"])).isEmpty
           && names(CLIPictures.new(painter, since: began, sessions: ["thread-b"])) == ["thread-b/deep/other.webp"],
           "Codex pictures: only its threads' folders when known, picture files changed since the call, oldest first: \(names(cli.newPictures(painter, since: began, sessions: ["thread-a"])))")
    expect(cli.promptNotes(terminal: true).isEmpty && cli.promptNotes(terminal: false).isEmpty, "Codex adds no prompt notes")
}

// What Gemini's command line tool (agy) is started with, for one Answerer.ask per combination of the call (web and
// terminal rules = its folder of rules, pictures copied into a folder its prompt names, sessions, folders, Mac tools,
// model and thinking, prefix, wrapper, the prompt's byte limit), compared with gemini_cli.golden. Written with Answerer's
// own Gemini branch before GeminiCLI (A5) took it over. Each launch also writes down the files the call made for itself
// (its rule hook, the copied pictures) and what of them stays after the call. Then what a fake agy's output becomes
// (its result event in agy's or Claude's shape, failures) and what the chat is told while it answers (model, conversation).
// Write a new golden file only on purpose: AI_ILLUMINATI_WRITE_GEMINI_GOLDEN=<path> (then compare the diff by hand).
func geminiCLICapture() -> String {
    let home = AccountStore.home
    let fm = FileManager.default
    let root = URL(fileURLWithPath: home).appendingPathComponent("cli-adapter-gemini")
    try? fm.removeItem(at: root)
    try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    let picture = root.appendingPathComponent("dot.png"), second = root.appendingPathComponent("second.jpg")
    try! Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==")!.write(to: picture)
    try! Data([1, 2, 3]).write(to: second)
    let missing = root.appendingPathComponent("missing.png")
    let gemini = Account(id: "cli-gemini", provider: .gemini, name: "Gemini", dir: nil)
    let noWeb = Account(id: "cli-gemini-noweb", provider: .gemini, name: "Gemini", dir: nil)
    let noTerminal = Account(id: "cli-gemini-noterminal", provider: .gemini, name: "Gemini", dir: nil)
    let neither = Account(id: "cli-gemini-neither", provider: .gemini, name: "Gemini", dir: nil)
    // What AIs can use is app-wide (AICapabilities): each case sets what its fixture account stood for, Mac tools off as before.
    func follow(_ account: Account) {
        AICapabilities.set([noWeb, neither].contains(account) ? .off : .on, .web)
        AICapabilities.set([noTerminal, neither].contains(account) ? .off : .on, .terminal)
        for c in [AICapability.screen, .input, .apps] { AICapabilities.set(.off, c) }
    }
    follow(gemini)
    // The user's own agy permission lists are kept beside the call's denials.
    let agySettings = URL(fileURLWithPath: home + "/.gemini/antigravity-cli/settings.json")
    try? fm.createDirectory(at: agySettings.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! #"{"permissions":{"allow":["read_url(example.org)"],"deny":["read_url(bad.example)"]},"other":1}"#.write(to: agySettings, atomically: true, encoding: .utf8)
    defer { Answerer.launchForTests = nil; Answerer.toolForTests = nil; try? fm.removeItem(at: agySettings) }
    let sessionID = CLICapture.sessionID
    let capture = CLICapture(root: root)
    let chatDir = URL(fileURLWithPath: Answerer.chatDir)

    final class Called { var before = false }
    struct Case {
        var name: String
        var account: Account
        var web = false
        var images: [URL] = []
        var session: (resume: Bool, system: String?)? = nil
        var progress = false
        var prompt = "Say hi."
        var change: (inout RunConditions, Called) -> Void = { _, _ in }
    }
    let folder = root.appendingPathComponent("linked")
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    func folders() -> RunConditions.Folders {
        RunConditions.Folders(directory: folder, arguments: { arguments, run, web in arguments + ["--add-dir", folder.path, "--run-in", run.lastPathComponent.hasPrefix("stateless-") ? "stateless" : run.path, "--web", "\(web)"] },
                              read: { _, _, _ in ("", []) })
    }
    let screen = RunConditions.ScreenTools(arguments: { arguments, dir in arguments + ["--screen", dir.path] }, finish: {})
    // The prompt's limit is in bytes: 180,000 passes, one more fails; Korean letters count three each.
    let atLimit = String(repeating: "a", count: 180_000), overLimit = String(repeating: "a", count: 180_001)
    let koreanAtLimit = String(repeating: "가", count: 60_000), koreanOver = String(repeating: "가", count: 60_001)
    let nearLimit = String(repeating: "a", count: 179_500)
    let cases: [Case] = [
        Case(name: "plain", account: gemini),
        Case(name: "web", account: gemini, web: true),
        Case(name: "progress", account: gemini, web: true, progress: true),
        Case(name: "search-only", account: gemini, web: true) { r, _ in r.searchOnly = true },
        Case(name: "search-only-no-web", account: gemini) { r, _ in r.searchOnly = true },
        Case(name: "search-only-web-rule-off", account: noWeb, web: true) { r, _ in r.searchOnly = true },
        Case(name: "web-rule-off", account: noWeb, web: true),
        Case(name: "terminal-rule-off", account: noTerminal, web: true),
        Case(name: "both-rules-off", account: neither, web: true),
        Case(name: "session-new", account: gemini, session: (false, nil)),
        Case(name: "session-resume-system-progress", account: gemini, web: true, session: (true, "Be brief."), progress: true),
        Case(name: "session-web-rule-off", account: noWeb, session: (true, nil)),
        Case(name: "images", account: gemini, images: [picture]),
        Case(name: "images-two-progress", account: gemini, images: [picture, second], progress: true),
        Case(name: "images-web-rule-off", account: noWeb, images: [picture]),
        Case(name: "images-session", account: gemini, images: [picture], session: (true, nil)),
        Case(name: "images-folders", account: gemini, images: [picture]) { r, _ in r.folders = folders() },
        Case(name: "images-folders-rules-off", account: neither, images: [picture, second]) { r, _ in r.folders = folders() },
        Case(name: "images-screen", account: gemini, images: [picture]) { r, _ in r.screenTools = screen },
        Case(name: "images-missing", account: gemini, images: [picture, missing]) { r, c in r.beforeStart = { c.before = true } },
        Case(name: "images-search-only", account: gemini, web: true, images: [picture]) { r, _ in r.searchOnly = true },
        Case(name: "before-start", account: gemini) { r, c in r.beforeStart = { c.before = true } },
        Case(name: "model-effort", account: gemini) { r, _ in r = r.picking(model: "gemini-3-flash", effort: "low") },
        Case(name: "effort", account: gemini) { r, _ in r = r.picking(model: nil, effort: "low") },
        Case(name: "think-hard", account: gemini) { r, _ in r = r.thinkingHard() },
        Case(name: "think-harder-progress", account: gemini, progress: true) { r, _ in r = r.thinkingHarder() },
        Case(name: "folders", account: gemini, web: true) { r, _ in r.folders = folders() },
        Case(name: "folders-rules-off", account: neither, web: true) { r, _ in r.folders = folders() },
        Case(name: "folders-session-progress", account: gemini, session: (true, "Be brief."), progress: true) { r, _ in r.folders = folders() },
        Case(name: "screen", account: gemini) { r, _ in r.screenTools = screen },
        Case(name: "screen-progress", account: gemini, progress: true) { r, _ in r.screenTools = screen },
        Case(name: "screen-rules-off", account: noWeb) { r, _ in r.screenTools = screen },
        Case(name: "screen-session", account: gemini, session: (false, nil)) { r, _ in r.screenTools = screen },
        Case(name: "screen-folders", account: gemini) { r, _ in r.folders = folders(); r.screenTools = screen },
        Case(name: "screen-finish-only", account: gemini) { r, _ in r.screenTools = .init(finish: {}) },
        Case(name: "prefix", account: gemini) { r, _ in r.prefix = ["--debug"] },
        Case(name: "prefix-images-rules-off", account: neither, images: [picture]) { r, _ in r.prefix = ["--debug"] },
        Case(name: "wrapper-group-environment", account: gemini) { r, _ in
            r.wrapper = ["/usr/bin/env", "-i"]; r.processGroup = true
            r.environment = { var e = $0; e["CLI_ADAPTER_TEST"] = "1"; return e }
        },
        Case(name: "long-at-limit", account: gemini, prompt: atLimit),
        Case(name: "long-over-limit", account: gemini, prompt: overLimit),
        Case(name: "long-korean-at-limit", account: gemini, images: [picture], prompt: koreanAtLimit),
        Case(name: "long-korean-over-limit", account: gemini, prompt: koreanOver),
        Case(name: "long-over-limit-images", account: gemini, images: [picture], prompt: overLimit) { r, c in r.beforeStart = { c.before = true } },
        Case(name: "long-folders-over-limit", account: gemini, prompt: nearLimit) { r, _ in r.folders = folders() },
    ]
    // The long prompts are named by their size, not written out (one pass: searching one long run inside another is slow).
    let runs = try! NSRegularExpression(pattern: "a{1000,}|가{1000,}")
    func short(_ text: String) -> String {
        let ns = text as NSString
        var out = "", last = 0
        for match in runs.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            out += "<prompt \(ns.substring(with: match.range).utf8.count) bytes>"
            last = match.range.location + match.range.length
        }
        return out + ns.substring(from: last)
    }
    func entries(_ dir: URL) -> Set<String> { Set((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []) }
    // A folder the call made: its files (name and size; the hook's JSON in full).
    func made(_ dir: URL, _ label: String) -> String {
        guard let walker = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else { return "" }
        var out = ""
        for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            let name = url.path.components(separatedBy: "/" + dir.lastPathComponent + "/").last ?? url.lastPathComponent
            let data = (try? Data(contentsOf: url)) ?? Data()
            out += "file: \(label)/\(name) \(data.count) bytes" + (name.hasSuffix(".json") ? " " + CLICapture.line(capture.clean(CLICapture.sorted(String(decoding: data, as: UTF8.self)))) : "") + "\n"
        }
        return out
    }
    Answerer.toolForTests = "/fixed/agy"
    var out = ""
    for c in cases {
        follow(c.account)
        var run = RunConditions()
        let called = Called()
        c.change(&run, called)
        var launches: [String] = []
        let before = (chat: entries(chatDir), linked: entries(folder))
        Answerer.launchForTests = { launch in
            var text = capture.describe(launch, c.account)
            // What the call made for itself, while it runs: its working folder (rules, pictures) and every --add-dir of this call.
            var dirs = [launch.directory.path]
            for (i, argument) in launch.arguments.enumerated() where argument == "--add-dir" && i + 1 < launch.arguments.count && !dirs.contains(launch.arguments[i + 1]) {
                dirs.append(launch.arguments[i + 1])
            }
            for dir in dirs.map({ URL(fileURLWithPath: $0) }) where dir.lastPathComponent.hasPrefix("gemini-pictures-") || dir.lastPathComponent.hasPrefix("stateless-") {
                text += made(dir, dir.lastPathComponent.hasPrefix("gemini-pictures-") ? "pictures" : "stateless")
            }
            launches.append(text)
            return .success("captured")
        }
        let session = c.session.map { NativeSessionCall(id: sessionID, resume: $0.resume, directory: root, system: $0.system) }
        let result = Answerer.ask(c.account, prompt: c.prompt, timeout: 60, images: c.images, web: c.web, session: session, run: run,
                                  progress: c.progress ? { _ in } : nil)
        out += "== \(c.name)\n"
        switch result {
        case .success(let text): out += "result: \(text)\n"
        case .failure(let failure): out += "result: failure \(failure)\n"
        }
        if called.before { out += "before-start: called\n" }
        for launch in launches { out += short(launch) }
        // What stays after the call (the chat folder's and the linked folder's new entries).
        for name in entries(chatDir).subtracting(before.chat).sorted() { out += "left: chat/" + capture.clean(name) + "\n" }
        for name in entries(folder).subtracting(before.linked).sorted() { out += "left: linked/" + capture.clean(name) + "\n" }
        for name in entries(chatDir).subtracting(before.chat) { try? fm.removeItem(at: chatDir.appendingPathComponent(name)) }
        for name in entries(folder).subtracting(before.linked) { try? fm.removeItem(at: folder.appendingPathComponent(name)) }
    }
    Answerer.launchForTests = nil; Answerer.toolForTests = nil

    // A fake agy that prints what FAKE_END says and ends with FAKE_EXIT; it writes down where it ran and the pictures there.
    let fake = root.appendingPathComponent("fake")
    try! fm.createDirectory(at: fake, withIntermediateDirectories: true)
    try! #"""
    import json, os, sys
    D, args, mode = sys.argv[1], sys.argv[2:], os.environ.get('FAKE_END', 'agy')
    cid = '11111111-2222-3333-4444-555555555555'
    seen = sorted(os.listdir('.')) if os.path.basename(os.getcwd()).startswith('gemini-pictures-') else []
    json.dump({'cwd_pictures': seen}, open(os.path.join(D, 'call.json'), 'w'))
    def say(o): print(json.dumps(o), flush=True)
    if mode == 'agy':
        say({'event': 'init', 'conversation_id': cid}); say({'event': 'message', 'text': 'partial'})
        say({'event': 'result', 'result': {'status': 'SUCCESS', 'response': '  from agy  ', 'conversation_id': cid}})
    elif mode == 'claude-shape':
        say({'type': 'result', 'is_error': False, 'result': 'old shape', 'session_id': cid})
    elif mode == 'two-results':
        say({'event': 'result', 'result': {'status': 'SUCCESS', 'response': 'first'}})
        say({'event': 'result', 'result': {'status': 'SUCCESS', 'response': 'last'}})
    elif mode == 'error':
        say({'event': 'result', 'result': {'status': 'FAILED', 'error': 'quota reached', 'conversation_id': cid}})
    elif mode == 'error-empty':
        say({'event': 'result', 'result': {'status': 'CANCELLED', 'error': ''}})
    elif mode == 'empty-answer':
        say({'event': 'result', 'result': {'status': 'SUCCESS', 'response': '   '}})
    elif mode == 'none':
        print('not json'); sys.stderr.write('agy broke\n')
    sys.exit(int(os.environ.get('FAKE_EXIT', '0')))
    """#.write(to: fake.appendingPathComponent("fake.py"), atomically: true, encoding: .utf8)
    let script = fake.appendingPathComponent("agy")
    try! "#!/bin/sh\nexec /usr/bin/python3 -I '\(fake.path)/fake.py' '\(fake.path)' \"$@\"\n".write(to: script, atomically: true, encoding: .utf8)
    try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    Answerer.toolForTests = script.path
    for (name, end, exit, images, progress) in [("answer-agy", "agy", 0, [URL](), true), ("answer-claude-shape", "claude-shape", 0, [], true),
                                                ("answer-two-results", "two-results", 0, [], false), ("answer-error", "error", 0, [], true),
                                                ("answer-error-empty", "error-empty", 0, [], false), ("answer-empty", "empty-answer", 0, [], false),
                                                ("answer-none", "none", 1, [], false), ("answer-exit-after-result", "agy", 2, [], false),
                                                ("answer-images", "agy", 0, [picture, second], true)] {
        try? fm.removeItem(at: fake.appendingPathComponent("call.json"))
        var run = RunConditions()
        run.environment = { var e = $0; e["FAKE_END"] = end; e["FAKE_EXIT"] = "\(exit)"; return e }
        let before = entries(chatDir)
        var reports: [String] = []
        let lock = NSLock()
        let result = Answerer.ask(gemini, prompt: "Say hi.", timeout: 60, images: images, run: run, progress: progress ? { update in
            lock.lock(); defer { lock.unlock() }
            switch update {
            case .model(let name): reports.append("model: " + name)
            case .session(let id): reports.append("session: " + id)
            case .text(let text): reports.append("text: " + text)
            case .activity(let text): reports.append("activity: " + text)
            default: reports.append("other")
            }
        } : nil)
        out += "== \(name)\n"
        switch result {
        case .success(let text): out += "result: " + CLICapture.line(text) + "\n"
        case .failure(let failure): out += "result: failure " + CLICapture.line(capture.clean("\(failure)")) + "\n"
        }
        for report in reports { out += "report: " + CLICapture.line(capture.clean(report)) + "\n" }
        if let data = try? Data(contentsOf: fake.appendingPathComponent("call.json")),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for file in object["cwd_pictures"] as? [String] ?? [] { out += "ran-with: " + file + "\n" }
        }
        for name in entries(chatDir).subtracting(before).sorted() { out += "left: chat/" + capture.clean(name) + "\n" }
    }
    Answerer.toolForTests = nil
    try? fm.removeItem(at: root)
    return out
}

func testGeminiCLI() {
    let captured = geminiCLICapture()
    if let path = ProcessInfo.processInfo.environment["AI_ILLUMINATI_WRITE_GEMINI_GOLDEN"] {
        try! captured.write(toFile: path, atomically: true, encoding: .utf8)
        print("wrote \(path)")
    }
    let golden = (try? String(contentsOfFile: "tools/tests/gemini_cli.golden", encoding: .utf8)) ?? "(missing)"
    let mine = captured.components(separatedBy: "\n"), theirs = golden.components(separatedBy: "\n")
    if mine != theirs {
        let first = zip(mine, theirs).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(mine.count, theirs.count)
        expect(false, "Gemini launches differ from gemini_cli.golden at line \(first + 1): got \(mine.indices.contains(first) ? mine[first] : "(end)") / golden \(theirs.indices.contains(first) ? theirs[first] : "(end)")")
    }
    // Its image tool's files: brain/<conversation>/<picture> at the top of the folder (not scratch/), pictures only, changed
    // since the call began (2 s early), oldest first; conversation ids match in any case.
    guard let cli = CLIAdapters.adapter(.gemini) else { return expect(false, "Gemini has a CLI adapter") }
    let painter = Account(id: "cli-gemini-painter", provider: .gemini, name: "Gemini", dir: nil)
    // Folders of this test's own (another test may use the brain folder at the same time).
    let brain = GeminiCLI.brain, fm = FileManager.default
    let began = Date()
    func put(_ path: String, _ age: TimeInterval) {
        let url = brain.appendingPathComponent(path)
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data([1]).write(to: url)
        try! fm.setAttributes([.modificationDate: began.addingTimeInterval(-age)], ofItemAtPath: url.path)
    }
    put("cli-conv-a/new.png", 0); put("cli-conv-a/older.JPG", 1); put("cli-conv-a/notes.txt", 0); put("cli-conv-a/old.png", 60)
    put("cli-conv-a/scratch/draft.png", 0); put("cli-conv-b/other.webp", 0)
    let base = brain.resolvingSymlinksInPath().path + "/"
    let names = { (urls: [URL]) in urls.map { $0.resolvingSymlinksInPath().path.replacingOccurrences(of: base, with: "") }.filter { $0.hasPrefix("cli-conv-") } }
    expect(names(cli.newPictures(painter, since: began, sessions: ["CLI-CONV-A"])) == ["cli-conv-a/older.JPG", "cli-conv-a/new.png"]
           && Set(names(cli.newPictures(painter, since: began, sessions: nil))) == ["cli-conv-a/older.JPG", "cli-conv-a/new.png", "cli-conv-b/other.webp"]
           && names(cli.newPictures(painter, since: began, sessions: ["cli-conv-c"])).isEmpty
           && names(CLIPictures.new(painter, since: began, sessions: ["cli-conv-b"])) == ["cli-conv-b/other.webp"],
           "Gemini pictures: only its conversations' folders when known, top-level picture files changed since the call, oldest first: \(names(cli.newPictures(painter, since: began, sessions: ["cli-conv-a"])))")
    for name in ["cli-conv-a", "cli-conv-b"] { try? fm.removeItem(at: brain.appendingPathComponent(name)) }
    var state = StreamState(every: 0) { _ in expect(false, "Gemini reports nothing from a stream") }
    cli.streamEvent(["event": "result", "result": ["status": "SUCCESS", "response": "x"]], into: &state)
    expect(state.text.isEmpty && !Account.Provider.gemini.traits.streams && Account.Provider.gemini.traits.maxPromptBytes == 180_000
           && cli.promptNotes(terminal: true).isEmpty && cli.promptNotes(terminal: false).isEmpty,
           "Gemini streams nothing, takes 180,000 prompt bytes and adds no prompt notes")
    expect(cli.appServer(["-p", "x"], call: CLICall(prompt: "", images: [], web: false, searchOnly: false, session: nil, run: RunConditions(), model: nil,
                                                   effort: nil, timeout: 60, chatDir: "/tmp", outFile: "/tmp/out", permissions: .init(terminal: true, web: true, chrome: false),
                                                   watched: true, streamed: false, live: false, workspace: { $0 })) == nil,
           "Gemini runs no server")
}

// B1/B3. The fake marks readiness before reading, requires exactly one line and EOF, then outlives its result.
private func testClaudeScreenProcess() {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("screen-cli-" + UUID().uuidString)
    try! fm.createDirectory(at: root, withIntermediateDirectories: true)
    let script = root.appendingPathComponent("claude")
    try! #"""
    #!/usr/bin/python3 -I
    import json, os, sys, time
    from pathlib import Path
    root, pid = Path(__file__).parent, str(os.getpid())
    time.sleep(.35)
    if (root / 'close-input').exists():
        (root / 'close-input').unlink()
        os.close(0)
        (root / ('ready-' + pid)).touch()
        time.sleep(1)
        sys.exit(1)
    (root / ('ready-' + pid)).touch()
    line = sys.stdin.readline()
    if not line: sys.exit()
    assert not sys.stdin.read()
    msg = json.loads(line)
    assert msg['type'] == 'user'
    with (root / ('sent-' + pid)).open('w') as f:
        json.dump(dict(args=sys.argv[1:], config=os.environ['CLAUDE_CONFIG_DIR'], guard=os.environ['EYE_GUARD'],
                       isolated=os.path.samefile('.', root.parent / '.ai-illuminati' / 'chat'), blocks=msg['message']['content']), f)
    print(json.dumps(dict(type='stream_event', event=dict(type='content_block_delta',
          delta=dict(type='text_delta', text='answer')))), flush=True)
    print(json.dumps(dict(type='result', result=pid, session_id=pid, usage=dict(input_tokens=17, output_tokens=2))), flush=True)
    label = msg['message']['content'][0]['text']
    if label == 'check':
        # Both pipes can close before the wrapper exits. The exit event must still wait for the PID.
        os.close(1)
        os.close(2)
        time.sleep(.70)
        os._exit(0)
    time.sleep(.70)
    if label == 'refill':
        # Hold this process open until the test observes the replacement starting.
        deadline = time.monotonic() + 4
        while not (root / 'release-refill').exists() and time.monotonic() < deadline:
            time.sleep(.01)
    print('trailing diagnostic', file=sys.stderr)
    """#.write(to: script, atomically: true, encoding: .utf8)
    try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    var account = Account(id: UUID().uuidString, provider: .claude, name: "Personal", dir: root.path + "/one")
    let ref = ModelRef.cloud(accountID: account.id, model: "haiku", effort: "low")
    ModelHub.update(accounts: [account], usage: [:])
    let saved = Answerer.toolForTests
    Answerer.toolForTests = script.path
    defer {
        Answerer.toolForTests = saved
        ModelHub.update(accounts: [], usage: [:])
        try? fm.removeItem(at: root)
    }
    var run = RunConditions()
    run.environment = { base in
        var env = base
        env["AI_ILLUMINATI_PROJECT_PROCESS"] = nil
        env["EYE_GUARD"] = "isolated"
        return env
    }
    let caller = ModelHub.screenCaller(ref, run: run)
    defer { caller.cancel() }
    let images = [Data([1, 2]), Data(repeating: 3, count: 180000), Data([4])]
    func ready() -> Set<String> {
        Set(((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasPrefix("ready-") }.map { String($0.dropFirst(6)) })
    }
    func wait(_ check: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(5)
        while !check() && Date() < end { Thread.sleep(forTimeInterval: 0.01) }
        return check()
    }
    func sent(_ pid: String) -> [String: Any] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("sent-" + pid)),
              let log = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return log
    }
    func measure(_ label: String, _ call: (any ScreenCloudCall)?, whole: Bool = false) -> (pid: String, first: Int) {
        let start = ProcessInfo.processInfo.systemUptime, lock = NSLock()
        var events: [String] = [], times: [String: Int] = [:], text = ""
        func ms() -> Int { Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
        func event(_ name: String) { lock.withLock { events.append(name); times[name] = ms() } }
        let result: Result<String, ModelFailure>
        if let call {
            result = try! call.send(prompt: label, images: images, timeout: 6, cancel: RunCancellation(), event: event,
                                    onText: whole ? nil : { text = $0 })
        } else {
            result = try! ModelHub.screenCall(ref, prompt: label, images: images, run: run, timeout: 6,
                                              cancel: RunCancellation(), event: event) { text = $0 }
        }
        let returned = ms(), pid = (try? result.get()) ?? ""
        expect(lock.withLock { events == ["launch", "first", "result"] } && text == (whole ? "" : "answer") && !pid.isEmpty,
               "screen \(label) returns the result before exit: \(result)")
        if label == "refill" {
            expect(wait { !fm.fileExists(atPath: root.appendingPathComponent("close-input").path) },
                   "screen refill starts the replacement before reaping")
            expect(lock.withLock { times["exit"] == nil } && Int32(pid).map { kill($0, 0) == 0 } == true,
                   "screen refill is still running when the replacement starts")
            try! Data().write(to: root.appendingPathComponent("release-refill"))
        }
        expect(wait { lock.withLock { times["exit"] != nil } }, "screen \(label) reaped")
        let offsets = lock.withLock { times }, first = offsets["first"] ?? -1, exit = offsets["exit"] ?? -1
        print("Eye fake \(label) ms first=\(first) result=\(offsets["result"] ?? -1) return=\(returned) exit=\(exit)")
        expect(exit - returned > 350 && Int32(pid).map { kill($0, 0) != 0 } == true, "screen \(label) skipped tail, child gone")
        let log = sent(pid), blocks = log["blocks"] as? [[String: Any]] ?? []
        let pictures = blocks.compactMap { ($0["source"] as? [String: String])?["data"] }
        expect(blocks.first?["text"] as? String == label && pictures == images.map { $0.base64EncodedString() },
               "screen \(label) sent this prompt and the three images in order")
        expect(log["config"] as? String == account.dir && log["guard"] as? String == "isolated" &&
               log["isolated"] as? Bool == true, "screen \(label) isolation")
        return (pid, first)
    }
    let cold = measure("cold", nil)
    for _ in 0..<5 { caller.warm() }
    expect(wait { ready().count >= 2 }, "screen spare ready before input")
    let idle = ready().subtracting([cold.pid])
    let warm = measure("warm", caller)
    expect(idle == [warm.pid] && warm.first + 150 < cold.first, "one spare consumed, startup skipped")
    let args = sent(warm.pid)["args"] as? [String] ?? []
    expect(args == sent(cold.pid)["args"] as? [String] && args.contains("haiku") && args.contains("low") &&
           args.contains("--no-session-persistence") && args.contains("--no-chrome"), "cold and spare use identical flags")
    expect(wait { ready().count >= 3 }, "screen send replenished the spare")
    let checkSpare = ready().subtracting([cold.pid, warm.pid])
    let check = measure("check", caller, whole: true)
    expect(checkSpare == [check.pid], "a whole-answer check can consume the prepared stream")
    expect(wait { ready().count >= 4 }, "check replenished the spare")
    let stale = ready().subtracting([cold.pid, warm.pid, check.pid])
    account.dir = root.path + "/two"
    ModelHub.update(accounts: [account], usage: [:])
    let moved = measure("moved", caller)
    expect(stale.count == 1 && !stale.contains(moved.pid) && stale.allSatisfy { sent($0).isEmpty }, "changed folder goes cold")
    expect(wait { ready().count >= 6 }, "new account spare ready")
    let beforeBreak = ready()
    try! Data().write(to: root.appendingPathComponent("close-input"))
    _ = measure("refill", caller)
    expect(wait { ready().count > beforeBreak.count }, "spare started with closed stdin")
    let broken = ready().subtracting(beforeBreak)
    let recovered = measure("recovered", caller)
    expect(!broken.contains(recovered.pid) && broken.allSatisfy { sent($0).isEmpty }, "broken input falls back cold")
    expect(wait { ready().count >= 9 }, "spare ready to cancel")
    let pids = ready().compactMap { Int32($0) }
    caller.cancel()
    expect(wait { pids.allSatisfy { kill($0, 0) != 0 } }, "cancel reaps unused spares")
    let ledger = (try? String(contentsOf: TokenLedger.appFile, encoding: .utf8)) ?? ""
    let rows = ledger.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        .filter { $0["account"] as? String == account.id }
    expect(rows.count == 6 && rows.allSatisfy { $0["kind"] as? String == "screen" }, "one screen usage per result, none for idle processes")

    // The same adapter and unlogged flags outside an ephemeral screen call still wait for the exit status.
    let ordinary = try! ModelHub.withTemporaryImage(images[0]) { url in
        Answerer.stream(account, prompt: "ordinary", timeout: 6, images: [url], run: run) { _ in }
    }
    let ordinaryPID = (try? ordinary.get()).flatMap { Int32($0) }
    expect(ordinaryPID.map { kill($0, 0) != 0 } == true, "a non-ephemeral stream waits for process exit")

    // A send can take the spare before the preparing thread returns. Hold that thread there: the send must still refill.
    let gate = DispatchSemaphore(value: 0), reached = DispatchSemaphore(value: 0), holdLock = NSLock()
    var hold = true, held: Int32 = 0
    ClaudeScreenCall.publishedForTests = { pid in
        guard holdLock.withLock({ defer { hold = false }; if hold { held = pid }; return hold }) else { return }
        reached.signal()
        _ = gate.wait(timeout: .now() + 10)
    }
    let racer = ModelHub.screenCaller(ref, run: run)
    defer { ClaudeScreenCall.publishedForTests = nil; gate.signal(); racer.cancel() }
    let beforeRace = ready()
    racer.warm()
    expect(reached.wait(timeout: .now() + 5) == .success, "screen race spare published")
    let raced = measure("race", racer)
    expect(raced.pid == String(holdLock.withLock { held }), "screen race send took the held spare")
    expect(wait { !ready().subtracting(beforeRace).subtracting([raced.pid]).isEmpty },
           "a send that takes a just-published spare starts the next one")
    gate.signal()
    let raceLeft = ready().subtracting(beforeRace).subtracting([raced.pid]).compactMap { Int32($0) }
    racer.cancel()
    expect(wait { raceLeft.allSatisfy { kill($0, 0) != 0 } }, "screen race spare reaped on cancel")
}
