import Foundation
import AIAccounts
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
    AICapabilities.set(.on, for: chrome, .chrome)
    AICapabilities.set(.off, for: noWeb, .web)
    AICapabilities.set(.off, for: noWeb, .terminal)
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
        var run = RunConditions()
        c.change(&run)
        var launches: [Answerer.Launch] = []
        Answerer.launchForTests = { launch in launches.append(launch); return .success("captured") }
        let session = c.session.map { NativeSessionCall(id: sessionID, resume: $0.resume, directory: root, system: $0.system) }
        let result: Result<String, Answerer.Failure>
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
    expect(cli.newPictures(claude, since: .distantPast, sessions: nil).isEmpty && cli.promptNotes(terminal: true).isEmpty && cli.promptNotes(terminal: false).isEmpty,
           "Claude finds no pictures of its own and adds no prompt notes")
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
    AICapabilities.set(.off, for: noWeb, .web)
    AICapabilities.set(.off, for: noWeb, .terminal)
    AICapabilities.set(.off, for: noTerminal, .terminal)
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
    expect(cli.promptNotes(terminal: true).isEmpty && cli.promptNotes(terminal: false).isEmpty, "Codex adds no prompt notes yet (A6)")
}
