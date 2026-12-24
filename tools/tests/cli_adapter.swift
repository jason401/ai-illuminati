import Foundation
import AIAccounts
@testable import AIRuntime

// What Claude's command line tool is started with (arguments, environment, standard input, folder), for one
// Answerer.ask per combination of the call (session or not, web, search only, pictures, model and thinking,
// permission questions, progress, folders, Mac tools, prefix, wrapper), compared with claude_cli.golden.
// The golden file was written with Answerer's own Claude branch before ClaudeCLI (A3) took it over: the same launches
// before and after the move. Nothing is started (Answerer.launchForTests), except the steering call: steering needs a
// real process, so a fake claude writes down what it was given.
// Write a new golden file only on purpose: AI_ILLUMINATI_WRITE_CLI_GOLDEN=<path> (then compare the diff by hand).
func claudeCLICapture() -> String {
    let home = AccountStore.home
    let testRun = (home as NSString).deletingLastPathComponent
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

    let sessionID = "11111111-2222-3333-4444-555555555555"
    func clean(_ text: String) -> String {
        var text = text
        for (path, name) in [(root.path, "$ROOT"), (home, "$TEST_HOME"), (testRun, "$TEST_RUN")] where !path.isEmpty && path != "/" {
            text = text.replacingOccurrences(of: path, with: name).replacingOccurrences(of: path.replacingOccurrences(of: "/", with: "\\/"), with: name)
        }
        // The session id the test gives stays visible (a wrong id must not pass); ids made per call become <uuid>.
        return text.replacingOccurrences(of: sessionID, with: "<session>")
            .replacingOccurrences(of: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}", with: "<uuid>", options: .regularExpression)
    }
    func line(_ value: String) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: [value], options: [.withoutEscapingSlashes]), encoding: .utf8)!.dropFirst().dropLast().description
    }
    // JSON (Claude's --mcp-config, the stdin lines) with its keys sorted: dictionary order changes every run.
    func sorted(_ text: String) -> String {
        guard text.hasPrefix("{"), let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return text }
        return String(data: data, encoding: .utf8)!
    }
    func describe(_ launch: Answerer.Launch, _ account: Account) -> String {
        let base = account.environment
        var out = "exec: " + (launch.executable == launch.cli ? "<cli>" : clean(launch.executable)) + "\n"
        for argument in launch.arguments { out += "arg: " + line(argument == launch.cli ? "<cli>" : clean(sorted(argument))) + "\n" }
        out += "dir: " + clean(launch.directory.path) + "\n"
        out += "group: \(launch.processGroup)\n"
        for key in Set(base.keys).union(launch.environment.keys).sorted() where base[key] != launch.environment[key] {
            guard let value = launch.environment[key] else { out += "env-: \(key)\n"; continue }
            out += "env+: \(key)=" + line(clean(value)) + "\n"
        }
        for input in String(decoding: launch.input ?? Data(), as: UTF8.self).split(separator: "\n") { out += "in: " + line(clean(sorted(String(input)))) + "\n" }
        return out
    }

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
    expect(cli.newPictures(since: .distantPast, sessions: nil).isEmpty && cli.promptNotes(terminal: true).isEmpty && cli.promptNotes(terminal: false).isEmpty,
           "Claude finds no pictures of its own and adds no prompt notes")
}
