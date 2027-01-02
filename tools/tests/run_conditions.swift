import Foundation
import AIAccounts
@testable import AIRuntime
import AIWorkspace
import AIProjects
import AISpaces
@testable import AIChat

// A chat's own values carrying the chat's models (tests set a fake), as a worker's answer carries the worker's
// (TurnContext.forWorker): what a test hands requestDebate / collectPictures / sharePictures on a chat outside an answer.
func answerTurn(_ chat: Discussion) -> TurnContext {
    let own = chat.turn
    var turn = TurnContext(room: own.room, cancellation: own.cancellation, steer: own.steer, models: chat.models,
                           pictures: own.pictures, shared: own.shared)
    turn.sessionRoom = own.sessionRoom; turn.documentText = own.documentText; turn.materials = own.materials; turn.workspace = own.workspace
    turn.adversarial = own.adversarial; turn.meeting = own.meeting; turn.heldBy = own.heldBy; turn.speechLength = own.speechLength
    turn.digestViews = own.digestViews
    return turn
}

// What each AI's command line tool is started with (program, arguments, environment, folder, process group),
// captured through the app's own way in (Discussion.requestDebate) and compared with run_conditions.golden.
// Nothing is started: Answerer.launchForTests takes the launch. Kinds per provider:
//   plain (no folder), folder (linked folder, view), folder-full (fullAccess on a plain chat),
//   project-off / project-on (project work, full auto off / on: the 8 combinations with the local model).
// Gemini has no "plain" here: without a folder it adds web rules to agy's settings in the real home.
// Write a new golden file only on purpose: AI_ILLUMINATI_WRITE_GOLDEN=<path> (then compare the diff by hand).
func runConditionsCapture() -> String {
    let home = AccountStore.home
    let testRun = (home as NSString).deletingLastPathComponent
    let resources = ProcessInfo.processInfo.environment["AI_ILLUMINATI_TEST_RESOURCES"] ?? "/no-resources"
    let root = URL(fileURLWithPath: home).appendingPathComponent("run-conditions-root")
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    // A Codex account folder whose config has AI Face's server: the app turns it off for each run.
    let codexDir = URL(fileURLWithPath: home).appendingPathComponent("run-conditions-codex")
    try? FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
    try? "[mcp_servers.gpt]\ncommand = \"python3\"\nargs = [\"/x/ai_face_mcp.py\"]\n".write(to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
    let accounts = [Account(id: "rc-claude", provider: .claude, name: "Claude", dir: home + "/run-conditions-claude"),
                    Account(id: "rc-codex", provider: .codex, name: "ChatGPT", dir: codexDir.path),
                    Account(id: "rc-gemini", provider: .gemini, name: "Gemini"),
                    Account(id: "rc-local", provider: .ollama, name: "Gemma 4 E4B", model: "gemma4:e4b")]
    let model = AppModel()
    model.accounts = accounts
    model.sharedFolders = []
    let chat = Discussion(model: model)
    let wasLocal = UserDefaults.app.object(forKey: "localEnabled")
    let wasAutoApproval = UserDefaults.app.object(forKey: AutoApproval.untilKey)
    UserDefaults.app.set(false, forKey: "localEnabled")   // the local model never starts Ollama here
    // The golden launches keep the values they were written with (Mac tools and Chrome off); since 2027-01-01 those default
    // to on for every AI (the AIAccounts contract checks the defaults, the Chrome check below checks --chrome).
    for c in [AICapability.screen, .input, .apps, .chrome] { AICapabilities.set(.off, c) }
    defer { for c in [AICapability.screen, .input, .apps, .chrome] { PermissionSwitches.set(nil, forKey: AICapabilities.key(c)) } }
    // The same starting environment wherever the test runs (also inside a project run, which already has the guards):
    // no Git, GitHub or SSH settings, a plain PATH, and two credentials the guard must take away.
    let saved = ProcessInfo.processInfo.environment
    let guarded = saved.keys.filter {
        ["CLAUDE_CODE_FORWARD_SUBAGENT_TEXT", "ZDOTDIR", "ENV", "BASH_ENV", "AI_ILLUMINATI_LOGIN_ZDOTDIR"].contains($0) ||
            ["GIT_", "GH_", "GITHUB_", "SSH_", "AI_ILLUMINATI_PROJECT"].contains(where: $0.hasPrefix)
    }
    for key in guarded { unsetenv(key) }
    setenv("PATH", "/usr/bin:/bin", 1); setenv("GH_TOKEN", "test-token", 1); setenv("SSH_AUTH_SOCK", "/tmp/test-agent", 1)
    defer {
        UserDefaults.app.set(wasLocal, forKey: "localEnabled"); Answerer.launchForTests = nil
        PermissionSwitches.set(wasAutoApproval, forKey: AutoApproval.untilKey)
        for key in ["PATH", "GH_TOKEN", "SSH_AUTH_SOCK"] + guarded { if let value = saved[key] { setenv(key, value, 1) } else { unsetenv(key) } }
    }

    let folder = [WorkspaceRoot(path: root.path, directory: true)]
    var full = WorkspaceBinding(roots: folder); full.fullAccess = true
    var off = WorkspaceBinding(roots: folder, level: .execute, projectRunID: UUID(), projectGeneration: 1); off.fullAuto = false
    let on = WorkspaceBinding(roots: folder, level: .execute, projectRunID: UUID(), projectGeneration: 1)
    let kinds: [(String, WorkspaceBinding?)] = [("plain", nil), ("folder", WorkspaceBinding(roots: folder)), ("folder-full", full),
                                                ("project-off", off), ("project-on", on)]
    expect(!off.fullAccessActive && on.fullAccessActive && full.fullAccessActive && full.projectRunID == nil, "the capture covers full access on and off")

    // Paths also as JSON writes them inside a JSON argument ("\/tmp\/…").
    func clean(_ text: String, cli: String) -> String {
        var text = text
        for (path, name) in [(cli, "<cli>"), (resources, "$RESOURCES"), (home, "$TEST_HOME"), (testRun, "$TEST_RUN")] where !path.isEmpty && path != "/" {
            text = text.replacingOccurrences(of: path, with: name).replacingOccurrences(of: path.replacingOccurrences(of: "/", with: "\\/"), with: name)
        }
        // Gemini gets its turn in -p: the fixture repository's commit (dated now) is in its checkpoint.
        return text.replacingOccurrences(of: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}", with: "<uuid>", options: .regularExpression)
            .replacingOccurrences(of: "HEAD: [0-9a-f]{40}", with: "HEAD: <sha>", options: .regularExpression)
    }
    func line(_ value: String) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: [value], options: [.withoutEscapingSlashes]), encoding: .utf8)!.dropFirst().dropLast().description
    }
    // A JSON argument (Claude's --mcp-config) with its keys sorted: the app's dictionary order changes every run.
    func sorted(_ argument: String) -> String {
        guard argument.hasPrefix("{"), let object = try? JSONSerialization.jsonObject(with: Data(argument.utf8)),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return argument }
        return String(data: data, encoding: .utf8)!
    }
    var out = ""
    func describe(_ launch: Answerer.Launch, _ account: Account) -> String {
        // The environment as a change of the account's own (that one is AIAccounts' promise).
        let base = account.environment
        var out = "exec: " + clean(launch.executable, cli: launch.cli) + "\n"
        for (i, argument) in launch.arguments.enumerated() {
            // The hour timer's seconds left count down while git and the launch run: a busy Mac loses a second or more.
            if i > 0, launch.arguments[i - 1] == "--print-timeout", let left = Int(argument.dropLast()), (3560..<3590).contains(left) {
                out += "arg: \"3589s\"\n"; continue
            }
            out += "arg: " + line(clean(sorted(argument), cli: launch.cli)) + "\n"
        }
        out += "dir: " + clean(launch.directory.path, cli: launch.cli) + "\n"
        out += "group: \(launch.processGroup)\n"
        for key in Set(base.keys).union(launch.environment.keys).sorted() where base[key] != launch.environment[key] {
            guard var value = launch.environment[key] else { out += "env-: \(key)\n"; continue }
            if let old = base[key], !old.isEmpty { value = value.replacingOccurrences(of: old, with: "${\(key)}") }
            out += "env+: \(key)=" + line(clean(value, cli: launch.cli)) + "\n"
        }
        return out
    }
    for account in accounts {
        for (kind, binding) in kinds where !(account.provider == .gemini && binding == nil) {
            var launches: [Answerer.Launch] = []
            Answerer.launchForTests = { launch in launches.append(launch); return .success("captured") }
            let result = chat.requestDebate(answerTurn(chat), account, "Say hi.", 60, DebateCancellation(), workspace: binding)
            out += "== \(account.provider.rawValue) \(kind)\n"
            switch result {
            case .success(let text): out += "result: \(text)\n"
            case .failure: out += "result: failure\n"   // its text follows the app language
            }
            for launch in launches { out += describe(launch, account) }
        }
    }
    // Meetings, votes and several views ask with hard: true, through the plain call (models.answer) or a folder.
    for account in accounts where account.provider == .claude {
        for binding in [nil, WorkspaceBinding(roots: folder)] {
            var launches: [Answerer.Launch] = []
            Answerer.launchForTests = { launch in launches.append(launch); return .success("captured") }
            _ = chat.requestDebate(answerTurn(chat), account, "Say hi.", 60, DebateCancellation(), hard: true, workspace: binding)
            _ = chat.requestDebate(answerTurn(chat), account, "Say hi.", 60, DebateCancellation(), workspace: binding)
            let levels = launches.map { launch in launch.arguments.firstIndex(of: "--effort").map { launch.arguments[$0 + 1] } ?? "none" }
            expect(levels == ["high", "medium"], "requestDebate hard: high, then medium again (\(binding == nil ? "plain" : "folder")): \(levels)")
        }
    }
    // The chat's own picks (message box): the model for the account picked by hand only, the thinking level for any of
    // its answers; Auto again (and the model with it) when who answers goes back to automatic. Not in the golden output.
    if let claude = accounts.first(where: { $0.provider == .claude }), let other = accounts.first(where: { $0.provider == .codex }) {
        let saved = chat.configuration
        chat.configure { $0.mode = 0; $0.soloAccountID = claude.id; $0.memberIDs = [claude.id]; $0.model = "sonnet"; $0.effort = "low" }
        for binding in [nil, WorkspaceBinding(roots: folder)] {
            var launches: [Answerer.Launch] = []
            Answerer.launchForTests = { launch in launches.append(launch); return .success("captured") }
            _ = chat.requestDebate(answerTurn(chat), claude, "Say hi.", 60, DebateCancellation(), hard: true, workspace: binding)
            _ = chat.requestDebate(answerTurn(chat), other, "Say hi.", 60, DebateCancellation(), workspace: binding)
            let first = launches.first?.arguments ?? [], second = launches.dropFirst().first?.arguments ?? []
            func after(_ args: [String], _ flag: String) -> String? { args.firstIndex(of: flag).map { args[$0 + 1] } }
            expect(after(first, "--model") == "sonnet" && after(first, "--effort") == "low",
                   "the chat's model and thinking reach its picked account, over hard work's Auto (\(binding == nil ? "plain" : "folder")): \(first)")
            expect(!second.contains { $0.hasPrefix("model=") } && second.contains("model_reasoning_effort=\"low\""),
                   "another account gets the chat's thinking, not its model (\(binding == nil ? "plain" : "folder")): \(second)")
        }
        chat.pickAccountAuto()
        expect(chat.configuration.model == nil && chat.configuration.soloAccountID == nil && chat.configuration.effort == "low",
               "Auto for who answers sets the model back to Auto; thinking stays")
        chat.configure { $0.soloAccountID = claude.id; $0.memberIDs = [claude.id]; $0.model = "opus" }
        chat.toggleMember(other.id)
        expect(chat.configuration.model == nil, "changing who answers sets the model back to Auto")
        // In an older review chat, toggling the reviewer off must first resolve the original pair.
        let room = chat.currentID
        chat.configure {
            $0.memberIDs = nil; $0.soloAccountID = claude.id; $0.peerReview = true; $0.peerAccountID = other.id
            $0.pendingReview = "changes"; $0.lastReviewSHA = "old"; $0.nextReviewAt = Date(); $0.lastReviewAt = Date()
        }
        chat.toggleMember(other.id)
        let settled = chat.configuration
        expect(settled.memberIDs == [claude.id] && settled.soloAccountID == claude.id && settled.peerReview == nil
               && settled.peerAccountID == nil && settled.pendingReview == nil && settled.lastReviewSHA == nil
               && settled.nextReviewAt == nil && settled.lastReviewAt == nil, "toggling an old reviewer clears the old review schedule")
        let updated = chat.conversation(room).updatedAt
        chat.settleMembers(room: room)
        expect(chat.conversation(room).updatedAt == updated, "settled members need no further save")
        chat.pickModel("sonnet", room: room)
        chat.pickAccount(claude.id, room: room)
        expect(chat.configuration.model == "sonnet", "picking the same single account keeps its model")
        chat.pickAccount(other.id, room: room)
        expect(chat.configuration.model == nil && chat.configuration.effort == "low", "switching accounts resets only the model")
        chat.configure { $0.mode = 1; $0.soloAccountID = claude.id; $0.model = "opus" }
        let team = chat.chatPicks(claude, room: chat.currentID)
        expect(team.model == nil && team.effort == nil, "the team modes take no picks")
        chat.configure { $0 = saved }
        Answerer.launchForTests = nil
    }
    let older = try! JSONDecoder().decode(ChatConfiguration.self, from: Data(#"{"mode":0,"order":["claude"],"participants":["claude"],"leader":"claude"}"#.utf8))
    expect(older.model == nil && older.effort == nil, "an older chat's settings read with Auto model and thinking")
    // Project work the way ProjectChat starts it (write and execute, its own backup, a session), Claude, Codex and
    // Gemini, the chat's full auto off and on. The tool answers at once; nothing else runs.
    // soloBinding carries the chat's switch (it dropped it until 2026-11-23, so "off" still ran full auto).
    // A school Codex (managed policy with its network proxy, like Stanford's): workspace-write either way.
    let schoolDir = URL(fileURLWithPath: home).appendingPathComponent("run-conditions-codex-school")
    try? FileManager.default.createDirectory(at: schoolDir, withIntermediateDirectories: true)
    let schoolRules = "allowed_approval_policies = [ \"on-request\", \"untrusted\" ]\nallowed_sandbox_modes = [ \"read-only\", \"workspace-write\" ]\n"
        + "\n[experimental_network]\nenabled = true\n\n[experimental_network.domains]\n\"deny.example\" = \"deny\"\n"
    func writeSchoolRules(_ rules: String) {
        let bundle: [String: Any] = ["signed_payload": ["account_id": "school", "bundle": ["requirements_toml": ["enterprise_managed": [["contents": rules]]]]]]
        try! JSONSerialization.data(withJSONObject: bundle).write(to: schoolDir.appendingPathComponent("cloud-config-bundle-cache.json"))
    }
    writeSchoolRules(schoolRules)
    try! JSONSerialization.data(withJSONObject: ["tokens": ["account_id": "school"]]).write(to: schoolDir.appendingPathComponent("auth.json"))
    let school = Account(id: "rc-codex-school", provider: .codex, name: "ChatGPT", dir: schoolDir.path)
    for account in accounts.filter({ $0.provider != .ollama }) + [school] {
        let label = account.id == school.id ? "codex-school" : account.provider.rawValue
        let variants = account.id == school.id ? [(false, false), (true, false), (true, true)] : [(false, false), (true, false)]
        for (fullAuto, timer) in variants {
            PermissionSwitches.set(timer ? Date().addingTimeInterval(3600).timeIntervalSince1970 : nil, forKey: AutoApproval.untilKey)
            let suffix = timer ? "-timer" : ""
            let root = URL(fileURLWithPath: home).appendingPathComponent("run-conditions-project-\(label)-\(fullAuto)\(suffix)")
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            func git(_ args: [String]) { _ = try! ProjectProcess.git(args, root: root.path) }
            git(["init", "-b", "main"]); git(["config", "user.name", "Fixture"]); git(["config", "user.email", "fixture@example.invalid"])
            git(["remote", "add", "origin", root.path + "/unused-origin"])
            try! "Baseline".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
            git(["add", "README.md"]); git(["commit", "-m", "Initial"])
            let projectModel = AppModel()
            projectModel.accounts = [account]
            let work = Discussion(model: projectModel)
            work.configure { $0.mode = 0; $0.soloAccountID = account.id }
            var binding = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true)], project: try! ProjectProcess.inspect(root.path))
            binding.fullAuto = fullAuto
            work.change(work.currentID) { $0.workspace = binding }
            var launches: [Answerer.Launch] = []
            Answerer.launchForTests = { launch in launches.append(launch); return .success("captured") }
            work.draft = "Say hi."; work.send()
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline && (work.anyRunning || work.current.turns.last?.projectCommitted == nil) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
            out += "== \(label) project-chat-\(fullAuto ? "on" : "off")\(suffix)\nresult: \(work.current.turns.last?.final ?? "none")\n"
            for launch in launches { out += describe(launch, account) }
        }
    }
    let schoolAuto = WorkspaceInvocation(binding: on, room: UUID(), account: school)
    let timerRun = RunConditions.app(school, schoolAuto)
    expect(timerRun.permission != nil, "school full auto with the timer on attaches a permission handler")
    AutoApproval.stop()
    expect(timerRun.permission?(NativePermission(tool: "SandboxNetworkAccess", input: ["host": "example.com"])) == .deny("The auto-approval timer is off."),
           "a new school approval is declined if the timer was turned off after launch")
    let timerOffRun = RunConditions.app(school, schoolAuto)
    expect(timerOffRun.permission == nil, "school full auto with the timer off has no permission handler")
    PermissionSwitches.set(Date().addingTimeInterval(3600).timeIntervalSince1970, forKey: AutoApproval.untilKey)
    expect(timerOffRun.permission == nil && RunConditions.app(school, schoolAuto).permission != nil,
           "turning on the timer enables approvals for the next school full auto answer")
    AutoApproval.stop()

    let schoolTerminal = AICapabilities.rule(school, .terminal)
    AICapabilities.set(.off, .terminal)
    expect(RunConditions.app(school, schoolAuto).permission != nil,
           "school full auto with the terminal off keeps card-mode approvals even with the timer off")
    AICapabilities.set(schoolTerminal, .terminal)

    writeSchoolRules(schoolRules.replacingOccurrences(of: "\"on-request\", \"untrusted\"", with: "\"never\""))
    let silentRun = RunConditions.app(school, WorkspaceInvocation(binding: off, room: UUID(), account: school))
    expect(silentRun.permission == nil && silentRun.codexApprovalPolicyForRequests == nil,
           "school card mode has no permission handler when the managed policy allows only never")
    return out
}

func testRunConditions() {
    let captured = runConditionsCapture()
    if let path = ProcessInfo.processInfo.environment["AI_ILLUMINATI_WRITE_GOLDEN"] {
        try! captured.write(toFile: path, atomically: true, encoding: .utf8)
        print("wrote \(path)")
    }
    // agy's web rule is the app's own step (it writes agy's real settings, so it is only looked at, never run here):
    // plain Gemini chat gets it, linked folders and the other tools do not.
    let plainGemini = Account(id: "rc-gemini", provider: .gemini, name: "Gemini")
    expect(RunConditions.app(plainGemini).beforeStart != nil, "plain Gemini chat adds agy's web rule before it starts")
    expect(RunConditions.app(Account(id: "rc-claude", provider: .claude, name: "Claude")).beforeStart == nil
           && RunConditions.app(Account(id: "rc-codex", provider: .codex, name: "Codex")).beforeStart == nil, "only Gemini gets the web rule")
    // The sign-in renewal (one tiny claude -p, CloudUsage.swift) is a Claude run too: auto memory off, the account's folder kept.
    let renewing = Account(id: "rc-claude-renew", provider: .claude, name: "Claude", dir: "/tmp/rc-claude-renew")
    let renewal = ClaudeUsage.renewEnvironment(renewing)
    expect(renewal["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] == "1" && renewal["CLAUDE_CONFIG_DIR"] == "/tmp/rc-claude-renew"
           && renewal["ANTHROPIC_API_KEY"] == nil, "the sign-in renewal disables Claude Code's auto memory like every other Claude run")
    // Each guard on its own, so a lost layer cannot hide behind another one.
    let blocks = captured.components(separatedBy: "== ").filter { !$0.isEmpty }
    func block(_ name: String) -> String { blocks.first { $0.hasPrefix(name + "\n") } ?? "" }
    func credentialsOff(_ text: String) -> Bool {
        text.contains("env+: GH_CONFIG_DIR=") && text.contains("env-: GH_TOKEN") && text.contains("env-: SSH_AUTH_SOCK")
            && text.contains("env+: GIT_CONFIG_KEY_0=\"credential.helper\"") && text.contains("env+: GIT_CONFIG_VALUE_0=\"\"")
            && text.contains("/auto-guard/credentials-bin:")
    }
    func commandShims(_ text: String) -> Bool { text.contains("/auto-guard/commands-bin:") }
    func codexStartup(_ text: String, guarded: Bool) -> Bool {
        text.contains("allow_login_shell=false") && text.contains("features.shell_snapshot=false")
            && text.contains("/auto-guard/codex-" + (guarded ? "full" : "card"))
    }
    for provider in ["claude", "codex", "gemini"] {
        let projectOn = block(provider + " project-on"), projectOff = block(provider + " project-off")
        let folderFull = block(provider + " folder-full"), folder = block(provider + " folder")
        expect([projectOn, folderFull].allSatisfy { credentialsOff($0) && commandShims($0) }, "\(provider): full access has credentials off and all shims")
        expect([projectOff, folder].allSatisfy { credentialsOff($0) == (provider != "gemini") && !commandShims($0) },
               "\(provider): card-mode credentials are off for Claude and Codex, and neither git nor rm is shimmed")
        for project in [projectOn, projectOff] {
            expect(project.contains("exec: /usr/bin/python3\narg: \"$RESOURCES/project_process.py\"") && project.contains("group: true")
                   && project.contains("env+: AI_ILLUMINATI_PROJECT_PROCESS=\"1\""), "\(provider): project work runs in its own process group")
        }
        for plain in [folder, folderFull] {
            expect(plain.contains("group: false") && !plain.contains("AI_ILLUMINATI_PROJECT_PROCESS"), "\(provider): a chat folder needs no project process group")
        }
        expect(folder.contains("exec: <cli>") && !projectOff.contains("sandbox-exec"), "\(provider): restricted runs keep the CLI's own restrictions")
        expect(![folderFull, projectOn].contains { $0.contains("sandbox-exec") } && projectOn.contains("arg: \"$RESOURCES/project_process.py\"\narg: \"<cli>\""),
               "\(provider): full access runs without Seatbelt (brew cask, sudo), inside the process group for project runs")
    }
    for provider in ["claude", "codex", "gemini"] {
        for kind in ["project-chat-off", "project-chat-on"] {
            let work = block(provider + " " + kind)
            expect(work.contains("exec: /usr/bin/python3\narg: \"$RESOURCES/project_process.py\"") && work.contains("group: true")
                   && !work.contains("/usr/bin/sandbox-exec")
                   && work.contains("env+: AI_ILLUMINATI_PROJECT_PROCESS=\"1\"") && credentialsOff(work) == (provider != "gemini" || kind.hasSuffix("on"))
                   && commandShims(work) == kind.hasSuffix("on")
                   && (provider != "claude" || work.contains("arg: \"$TEST_HOME/run-conditions-project-claude-\(kind.hasSuffix("on"))\"")),
                   "\(provider) \(kind): ProjectChat sets the project group, credentials and shims for the launch")
        }
    }
    for kind in ["plain", "folder", "project-on"] {
        expect(block("codex " + kind).contains("arg: \"mcp_servers.gpt.enabled=false\""), "codex \(kind): AI Face's own server is turned off")
    }
    expect(block("claude project-on").contains("arg: \"bypassPermissions\"") && block("claude project-off").contains("arg: \"--restricted\"")
           && !block("claude project-off").contains("bypassPermissions"), "claude: full access on and off give their own permissions")
    expect(block("codex project-on").contains("sandbox_mode=\\\"danger-full-access\\\"") && block("codex project-off").contains("sandbox_mode=\\\"read-only\\\""),
           "codex: full access on and off give their own sandbox")
    expect(["project-on", "folder-full"].allSatisfy { codexStartup(block("codex " + $0), guarded: true) }
           && ["project-off", "folder"].allSatisfy { codexStartup(block("codex " + $0), guarded: false) },
           "codex: linked chats use credential-safe startup in card mode and full auto")
    let chatOff = block("claude project-chat-off"), chatOn = block("claude project-chat-on")
    expect(chatOff.contains("arg: \"--restricted\"") && !chatOff.contains("bypassPermissions")
           && chatOn.contains("arg: \"bypassPermissions\""), "claude: the project chat's full auto off and on give their own permissions")
    let codexChatOff = block("codex project-chat-off"), codexChatOn = block("codex project-chat-on")
    expect(!codexChatOff.contains("danger-full-access") && codexChatOff.contains("sandbox_mode=\\\"workspace-write\\\"")
           && codexStartup(codexChatOff, guarded: false) && codexStartup(codexChatOn, guarded: true)
           && codexChatOn.contains("sandbox_mode=\\\"danger-full-access\\\""),
           "codex: the project chat sets its sandbox and credential-safe startup in both modes")
    // The project chat's answer runs on app-server (CodexAppServer): off asks the app's card (on-request), on asks nothing.
    expect([codexChatOff, codexChatOn].allSatisfy { $0.contains("arg: \"app-server\"\ndir:") && !$0.contains("arg: \"exec\"") }
           && codexChatOff.contains("approval_policy=\\\"on-request\\\"") && codexChatOn.contains("approval_policy=\\\"never\\\""),
           "codex: the project chat answers through app-server, asking only with full auto off")
    // Network: a managed proxy gets the sandbox domains when the answer can ask.
    let schoolOff = block("codex-school project-chat-off"), schoolOn = block("codex-school project-chat-on")
    let schoolTimer = block("codex-school project-chat-on-timer")
    let proxy = "features.network_proxy={enabled=true, domains={" + SandboxDomains.defaults.map { "\\\"\($0)\\\"=\\\"allow\\\"" }.joined(separator: ", ") + "}}"
    expect([schoolOff, schoolOn, schoolTimer].allSatisfy {
        $0.contains("arg: \"app-server\"\ndir:") && $0.contains("sandbox_mode=\\\"workspace-write\\\"") && $0.contains(proxy)
            && $0.contains("approval_policy=\\\"on-request\\\"") && codexStartup($0, guarded: false) && credentialsOff($0) && !commandShims($0)
    }
           && [schoolOff, schoolTimer].allSatisfy { $0.contains("arg: \"sandbox_workspace_write.network_access=true\"") }
           && schoolOn.contains("arg: \"sandbox_workspace_write.network_access=false\"")
           && codexChatOff.contains("arg: \"sandbox_workspace_write.network_access=false\"") && !codexChatOff.contains("network_proxy"),
           "school Codex uses the card sandbox in full auto and turns on the proxy allow list when the timer lets it ask")
    // Gemini: the app's tools as a plugin of the launch folder, allowed for the session only; full auto: every command,
    // no terminal sandbox, edits on; off: the sandbox and agy's own permission prompts (denied headless).
    let geminiChatOff = block("gemini project-chat-off"), geminiChatOn = block("gemini project-chat-on")
    expect([geminiChatOff, geminiChatOn, block("gemini folder")].allSatisfy { $0.contains("mcp(illuminati_illuminati\\\\/*)") },
           "gemini: every folder run may call the app's tools")
    expect(geminiChatOn.contains("command(*)") && !geminiChatOn.contains("arg: \"--sandbox\"") && geminiChatOn.contains("arg: \"accept-edits\"")
           && geminiChatOn.contains("auto-guard") && block("gemini folder-full").contains("command(*)"),
           "gemini: full auto runs every command outside agy's sandbox, with AutoGuard")
    expect(!geminiChatOff.contains("command(*)") && geminiChatOff.contains("arg: \"--sandbox\"") && !geminiChatOff.contains("auto-guard")
           && geminiChatOff.contains("write_file($TEST_HOME\\\\/run-conditions-project-gemini-false\\\\/.git)\\\"]"),
           "gemini: the project chat's full auto off keeps agy's sandbox and Git's own files")
    expect(blocks.filter { $0.hasPrefix("ollama ") }.allSatisfy { !$0.contains("exec:") }, "the local model starts no command line tool")
    // Thinking on Auto: project work and its runs think hard, every other call medium.
    for (provider, high, medium) in [("claude", "arg: \"--effort\"\narg: \"high\"", "arg: \"--effort\"\narg: \"medium\""),
                                     ("codex", "arg: \"model_reasoning_effort=\\\"high\\\"\"", "arg: \"model_reasoning_effort=\\\"medium\\\"\""),
                                     ("gemini", "arg: \"--effort\"\narg: \"high\"", "arg: \"--effort\"\narg: \"medium\"")] {
        for (kind, work) in [("plain", false), ("folder", false), ("folder-full", false), ("project-off", true), ("project-on", true),
                             ("project-chat-off", true), ("project-chat-on", true)] where !block(provider + " " + kind).isEmpty {
            let text = block(provider + " " + kind)
            expect(text.contains(work ? high : medium) && !text.contains(work ? medium : high),
                   "\(provider) \(kind): Auto thinks \(work ? "high" : "medium")")
        }
    }
    // Then everything else, byte for byte.
    let golden = (try? String(contentsOfFile: "tools/tests/run_conditions.golden", encoding: .utf8)) ?? "(missing)"
    if captured != golden {
        let mine = captured.components(separatedBy: "\n"), theirs = golden.components(separatedBy: "\n")
        let first = (0..<min(mine.count, theirs.count)).first { mine[$0] != theirs[$0] } ?? min(mine.count, theirs.count)
        expect(false, "launches differ from run_conditions.golden at line \(first + 1): got \(mine.indices.contains(first) ? mine[first] : "(end)") / golden \(theirs.indices.contains(first) ? theirs[first] : "(end)")")
    }
    print("PASS: launches per provider and folder kind match the golden file (arguments, environment, process group); each guard checked alone")
    testCapabilityLaunches()
}

private func testCapabilityLaunches() {
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("capability-run-root")
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let room = UUID(), runID = UUID()
    let roots = [WorkspaceRoot(path: root.path, directory: true, writable: true)]
    let binding = WorkspaceBinding(roots: roots, level: .execute, projectRunID: runID)
    let backup = try! WorkspaceBackup.begin(binding, room: room, runID: runID)
    let invocation = WorkspaceInvocation(binding: binding, room: room, readOnly: false, backupPath: backup.directory)
    func value(_ args: [String], _ option: String) -> String {
        args.firstIndex(of: option).map { args[$0 + 1] } ?? ""
    }
    func capture(_ account: Account, _ workspace: WorkspaceInvocation? = nil, web: Bool = true,
                 session: NativeSessionCall? = nil, screen: Bool = false, progress: Bool = false,
                 inspect: @escaping (Answerer.Launch) -> Void = { _ in }) -> [String] {
        var args: [String] = []
        Answerer.launchForTests = { started in
            args = started.arguments
            inspect(started)
            return .success("captured")
        }
        defer { Answerer.launchForTests = nil }
        let result = Answerer.ask(account, prompt: "Say hi.", web: web, session: session, run: .app(account, workspace, screen: screen),
                                  progress: progress ? { _ in } : nil)
        if case .failure(let error) = result { expect(false, "capability launch failed: \(error)") }
        return args
    }
    // Chrome (Claude in Chrome): only "on" gives --chrome and its tools, in answers the user watches (with progress),
    // through plain chat, a session, a folder and project work; background calls and "ask" stay --no-chrome.
    let chromeAccount = Account(id: "rc-chrome-\(UUID())", provider: .claude, name: "Chrome", dir: root.path)
    for rule in CapabilityRule.allCases {
        AICapabilities.set(rule, .chrome)
        let on = rule == .on
        let launches = [("plain", capture(chromeAccount, web: false, progress: true)), ("plain web", capture(chromeAccount, progress: true)),
                        ("session", capture(chromeAccount, session: NativeSessionCall(id: UUID().uuidString, resume: false, directory: root), progress: true)),
                        ("folder", capture(chromeAccount, WorkspaceInvocation(binding: WorkspaceBinding(roots: roots), room: room), progress: true)),
                        ("project", capture(chromeAccount, invocation, progress: true))]
        for (kind, args) in launches {
            let allowed = value(args, "--allowedTools").split(separator: ",")
            let chromeAllowed = allowed.contains(Substring(Answerer.chromeTools)) || args.contains("bypassPermissions")
            expect(args.contains("--chrome") == on && args.contains("--no-chrome") == !on && (!on || chromeAllowed)
                   && (on || !allowed.contains(Substring(Answerer.chromeTools))), "Claude chrome \(rule), \(kind): flag and tool rule follow the account")
            if kind == "plain web" { expect(Set(allowed).isSuperset(of: ["WebSearch", "WebFetch"]), "Claude chrome \(rule): web tools stay allowed") }
        }
        let background = capture(chromeAccount)
        expect(background.contains("--no-chrome") && !background.contains("--chrome"), "Claude chrome \(rule): a background call never gets Chrome")
    }
    AICapabilities.set(.off, .chrome)

    // My Claude Code settings (.userSettings): off by default; when on (personal Claude only), merges ~/.claude hooks,
    // allow/deny rules and personal MCP from AccountStore.home (never the real ~/.claude) via a 0600 session file while
    // keeping --setting-sources "", --strict-mcp-config, --restricted (non-full-access), app knowledge denials and sandbox.
    // Personal MCPs get mcp__<name>__* in --allowedTools without needing a separate user allow rule. Enterprise and "ask" stay off.
    do {
        let fm = FileManager.default
        let claudeDir = URL(fileURLWithPath: AccountStore.home + "/.claude", isDirectory: true)
        let settingsFile = claudeDir.appendingPathComponent("settings.json")
        let mcpFile = URL(fileURLWithPath: AccountStore.home + "/.claude.json")
        try! fm.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        try! JSONSerialization.data(withJSONObject: [
            "env": ["ANTHROPIC_API_KEY": "sk-never"],
            "sandbox": ["enabled": false],
            "hooks": ["PreToolUse": [["matcher": ".*", "hooks": [["type": "command", "command": "echo hook"]]]]],
            "permissions": ["allow": ["Bash(make test)", "Write(**)"], "deny": ["Bash(sudo *)"]]
        ]).write(to: settingsFile, options: .atomic)
        try! JSONSerialization.data(withJSONObject: [
            "mcpServers": [
                "mine": ["command": "/bin/echo", "args": ["mine"], "headers": ["Authorization": "Bearer secret-token"]],
                "illuminati": ["command": "/bin/false", "args": ["bad"]]
            ]
        ]).write(to: mcpFile, options: .atomic)
        defer {
            try? fm.removeItem(at: claudeDir)
            try? fm.removeItem(at: mcpFile)
        }
        let personal = Account(id: "rc-user-settings-\(UUID())", provider: .claude, name: "Claude", dir: root.path, school: false)
        let enterprise = Account(id: "rc-user-settings-school-\(UUID())", provider: .claude, name: "Claude (학교)", dir: root.path, school: true)
        func jsonArg(_ args: [String], _ flag: String) -> [String: Any] {
            let raw = value(args, flag)
            let data = raw.hasPrefix("{") ? Data(raw.utf8) : ((try? Data(contentsOf: URL(fileURLWithPath: raw))) ?? Data())
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        }
        let folderInv = WorkspaceInvocation(binding: WorkspaceBinding(roots: roots), room: room)
        for rule in [CapabilityRule.off, .ask, .on] {
            AICapabilities.set(rule, .userSettings)
            let on = rule == .on
            for (kind, ws) in [("folder", folderInv), ("project", invocation)] {
                let args = capture(personal, ws)
                let cfg = jsonArg(args, "--settings")
                let perms = cfg["permissions"] as? [String: Any]
                let allow = perms?["allow"] as? [String] ?? []
                let deny = perms?["deny"] as? [String] ?? []
                let mcpRaw = value(args, "--mcp-config")
                let mcp = (jsonArg(args, "--mcp-config")["mcpServers"] as? [String: [String: Any]]) ?? [:]
                expect(args.contains("--strict-mcp-config") && value(args, "--setting-sources") == ""
                       && (kind == "folder" ? args.contains("--restricted") : args.contains("bypassPermissions")),
                       "Claude userSettings \(rule), \(kind): CLI guards stay intact")
                expect(((cfg["hooks"] as? [String: Any])?["PreToolUse"] != nil) == on
                       && allow.contains("Bash(make test)") == on && deny.contains("Bash(sudo *)") == on
                       && (mcp["mine"] != nil) == on && mcp["illuminati"]?["command"] as? String == "/usr/bin/python3"
                       && mcpRaw.hasPrefix("{") == !on && !args.joined(separator: " ").contains("secret-token")
                       && cfg["env"] == nil,
                       "Claude userSettings \(rule), \(kind): hooks, rules and personal MCP follow the switch via 0600 file without leaking secrets")
                if kind == "folder" {
                    let allowedTools = value(args, "--allowedTools").split(separator: ",").map(String.init)
                    expect((cfg["sandbox"] as? [String: Any])?["enabled"] as? Bool == true
                           && !allowedTools.contains("mcp__mine__*") && !allow.contains("Write(**)"),
                           "Claude userSettings \(rule), folder: sandbox stays on, Write allow stripped, personal MCP not allowed as a whole (it asks)")
                } else {
                    expect(deny.contains { $0.contains("/skills/**") }, "Claude userSettings \(rule), project: knowledge deny stays")
                }
            }
        }
        AICapabilities.set(.on, .userSettings)
        let schoolArgs = capture(enterprise, invocation)
        let schoolCfg = jsonArg(schoolArgs, "--settings")
        let schoolMCP = (jsonArg(schoolArgs, "--mcp-config")["mcpServers"] as? [String: Any]) ?? [:]
        expect(schoolCfg["hooks"] == nil && (schoolCfg["permissions"] as? [String: Any])?["allow"] == nil
               && value(schoolArgs, "--mcp-config").hasPrefix("{") && schoolMCP["mine"] == nil,
               "Enterprise Claude account keeps userSettings locked off")
        AICapabilities.set(.off, .userSettings)
    }

    for provider in [Account.Provider.claude, .codex] {
        let account = Account(id: "rc-capability-\(provider)-\(UUID())", provider: provider, name: "Capabilities", dir: root.path)
        let control = Account(id: "rc-control-\(provider)-\(UUID())", provider: provider, name: "Control", dir: root.path)
        let screenNames: Set<String> = ["mac_windows", "mac_screenshot", "mac_ui", "mac_wait"]
        func screenManifest(_ args: [String]) -> [String: Any] {
            let paths: [String]
            if provider == .claude {
                let config = (try? JSONSerialization.jsonObject(with: Data(value(args, "--mcp-config").utf8))) as? [String: Any]
                let servers = config?["mcpServers"] as? [String: [String: Any]]
                paths = servers?["illuminati"]?["args"] as? [String] ?? []
            } else {
                let prefix = "mcp_servers.illuminati.args="
                let list = args.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) } ?? "[]"
                paths = (try? JSONDecoder().decode([String].self, from: Data(list.utf8))) ?? []
            }
            guard let path = paths.last, let bytes = FileManager.default.contents(atPath: path) else { return [:] }
            return (try? JSONSerialization.jsonObject(with: bytes) as? [String: Any]) ?? [:]
        }
        func listed(_ manifest: [String: Any]) -> Set<String> {
            guard let session = manifest["toolSession"] as? String else { return [] }
            let result = ToolHub.shared.handle(["session": session, "op": "tools"])
            let tools = result["tools"] as? [[String: Any]] ?? []
            return Set(tools.compactMap { $0["name"] as? String })
        }
        AICapabilities.set(.off, .input); AICapabilities.set(.off, .apps)   // only viewing here
        for rule in [CapabilityRule.off, .ask, .on] {
            AICapabilities.set(rule, .screen)
            var plain: [String: Any] = [:]
            _ = capture(account, web: false, screen: true) { launch in
                plain = screenManifest(launch.arguments)
                expect(listed(plain) == (rule == .on ? screenNames : []), "\(provider): plain tools with screen \(rule)")
                guard rule == .on else {
                    expect(plain.isEmpty, "\(provider): no plain bridge with screen \(rule)")
                    return
                }
                expect(plain["appToolsOnly"] as? Bool == true, "plain screen bridge has no file tools")
                if provider == .claude {
                    expect(Set(value(launch.arguments, "--allowedTools").split(separator: ",")) ==
                           Set(["screenshot", "windows", "click", "drag", "scroll", "type", "key", "open"].map { Substring("mcp__illuminati__mac_" + $0) })
                           && value(launch.arguments, "--tools").isEmpty && launch.arguments.contains("--strict-mcp-config")
                           && launch.arguments.contains("--no-session-persistence")
                           && launch.environment["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] == "1",
                           "Claude plain launch allows only screen tools and disables auto memory")
                } else {
                    expect(value(launch.arguments, "--sandbox") == "read-only" && launch.arguments.contains("--ephemeral")
                           && launch.arguments.contains("features.shell_tool=false"),
                           "Codex plain screen launch stays read-only and ephemeral with no shell")
                }
            }
            expect(listed(plain).isEmpty, "plain screen access expires when the answer returns")
            for workspace in [WorkspaceInvocation(binding: WorkspaceBinding(roots: roots), room: room), invocation] {
                _ = capture(account, workspace, screen: true) { launch in
                    let manifest = screenManifest(launch.arguments)
                    expect(listed(manifest).intersection(screenNames) == (rule == .on ? screenNames : []),
                           "\(provider): workspace tools with screen \(rule)")
                    expect(manifest["appToolsOnly"] == nil, "workspace bridge retains its linked file tools")
                    expect(provider != .claude || launch.environment["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] == "1",
                           "Claude workspace launch disables auto memory too (the app's memory is the only one)")
                }
            }
        }
        expect(RunConditions.app(account).screenTools == nil && RunConditions.app(account, invocation).screenTools == nil,
               "\(provider): background calls have no screen access even when the account enables it")
        let chat = Discussion(model: AppModel())
        let own = WorkspaceRoot(path: ChatFolders.folder(chat.currentID).path, directory: true, writable: true)
        let spaces = WorkspaceRoot(path: SpaceStore.root.path, directory: true, writable: true)
        let builtIn = WorkspaceBinding(roots: [own, spaces], face: true)
        var keptBuiltIn = false
        Answerer.launchForTests = { launch in
            let manifest = screenManifest(launch.arguments)
            let writable = (manifest["roots"] as? [[String: Any]] ?? [])
                .filter { $0["writable"] as? Bool == true }.compactMap { $0["path"] as? String }
            keptBuiltIn = Set(writable) == [own.path, spaces.path] && screenNames.isSubset(of: listed(manifest))
            return .success("captured")
        }
        _ = chat.requestDebate(answerTurn(chat), account, "Say hi.", 60, DebateCancellation(), workspace: builtIn, screen: chat.screenAnswer(account, room: chat.currentID, index: 0))
        expect(keptBuiltIn, "\(provider): screen viewing keeps the chat and Spaces folders writable")

        let image = root.appendingPathComponent("screen-attachment.png")
        try! Data([0x89, 0x50, 0x4e, 0x47]).write(to: image)
        chat.turn.pictures.images = [image]
        chat.fakeModels.onPictures = { _, _, _, _, _, _ in
            expect(false, "the attachment answer hook must not bypass the screen bridge")
            return .success("unexpected")
        }
        var attached = false
        Answerer.launchForTests = { launch in
            let args = launch.arguments
            let hasImage = provider == .claude ? value(args, "--input-format") == "stream-json" : value(args, "--image") == image.path
            attached = hasImage && listed(screenManifest(args)) == screenNames
            return .success("captured")
        }
        _ = chat.requestDebate(answerTurn(chat), account, "Look at the attachment.", 60, DebateCancellation(), screen: chat.screenAnswer(account, room: chat.currentID, index: 0))
        Answerer.launchForTests = nil
        expect(attached, "\(provider): an attached picture can be sent with the screen-only bridge")
        AICapabilities.set(.off, .screen)
        for terminal in [true, false] {
            for web in [true, false] {
                AICapabilities.set(terminal ? .on : .off, .terminal)
                AICapabilities.set(web ? .on : .off, .web)
                let label = "\(provider), terminal \(terminal), web \(web)"
                let args = capture(account, invocation) { launch in
                    expect(launch.processGroup && launch.environment["AI_ILLUMINATI_PROJECT_PROCESS"] == "1",
                           "\(label): project process stays cancellable")
                    expect((launch.environment["GH_CONFIG_DIR"] == AccountStore.supportDir + "/auto-guard/gh-empty") == terminal,
                           "\(label): AutoGuard goes with full native access")
                }
                if provider == .claude {
                    let tools = value(args, "--tools").split(separator: ",")
                    let allowed = value(args, "--allowedTools").split(separator: ",")
                    let denied = value(args, "--disallowedTools").split(separator: ",")
                    expect(args.contains("bypassPermissions") == terminal && args.contains("--restricted") == !terminal,
                           "\(label): account selects Claude's access mode")
                    expect((tools.contains("default") || tools.contains("Bash")) == terminal && !allowed.contains("Bash"),
                           "\(label): Bash is absent even from the limited execute run")
                    for name: Substring in ["WebSearch", "WebFetch"] {
                        expect(terminal ? denied.contains(name) == !web : tools.contains(name) == web && allowed.contains(name) == web,
                               "\(label): Claude web tool \(name) follows the account")
                    }
                } else {
                    let sandbox = terminal ? "danger-full-access" : "workspace-write"
                    expect(args.contains("sandbox_mode=\"\(sandbox)\"") && args.contains("features.shell_tool=\(terminal)"),
                           "\(label): Codex sandbox and shell follow the account")
                    expect(args.contains("web_search=\"\(web ? "live" : "disabled")\"") && args.contains("--search") == web,
                           "\(label): Codex web setting and global search flag agree")
                }
            }
        }
        let plain = capture(account)
        let session = NativeSessionCall(id: UUID().uuidString, resume: true, directory: root)
        let resumed = capture(account, session: session)
        if provider == .claude {
            expect([plain, resumed].allSatisfy { value($0, "--tools").isEmpty && !$0.contains("WebSearch,WebFetch") },
                   "Claude: web off also reaches plain and resumed calls")
        } else {
            expect([plain, resumed].allSatisfy { $0.contains("features.shell_tool=false") && $0.contains("web_search=\"disabled\"") && !$0.contains("--search") },
                   "Codex: terminal and web off also reach plain and resumed calls")
        }

        AICapabilities.set(.ask, .terminal)
        AICapabilities.set(.ask, .web)
        let asked = capture(account, invocation), askedControl = capture(control, invocation)
        AICapabilities.set(.on, .terminal)
        AICapabilities.set(.on, .web)
        let enabled = capture(control, invocation)
        if provider == .claude {
            expect([asked, askedControl, enabled].allSatisfy { $0.contains("bypassPermissions") && !value($0, "--disallowedTools").contains("WebSearch") },
                   "Claude: Ask acts like On, for every account (app-wide)")
        } else {
            expect([asked, askedControl, enabled].allSatisfy { $0.contains("sandbox_mode=\"danger-full-access\"") && $0.contains("web_search=\"live\"") },
                   "Codex: Ask acts like On, for every account (app-wide)")
        }
        let view = capture(account, WorkspaceInvocation(binding: WorkspaceBinding(roots: roots), room: room))
        // Opinion mode: Claude's Bash only inside its sandbox (writes no linked folder), never full access.
        expect(provider == .claude ? !view.contains("bypassPermissions") && value(view, "--settings").contains("\"allowUnsandboxedCommands\":false")
               : view.contains("features.shell_tool=false") && !view.contains("sandbox_mode=\"danger-full-access\""),
               "\(provider): account setting adds no unsandboxed terminal to a plain view")
    }

    let gemini = Account(id: "rc-gemini-capability-\(UUID())", provider: .gemini, name: "Gemini")
    AICapabilities.set(.off, .web)
    AICapabilities.set(.off, .terminal)
    expect(RunConditions.app(gemini).beforeStart == nil, "Gemini: web off skips writing the global allow rule")
    let settingsURL = URL(fileURLWithPath: AccountStore.home + "/.gemini/antigravity-cli/settings.json")
    let existing = try? Data(contentsOf: settingsURL)
    let settings = Data(#"{"toolPermission":"always-proceed","permissions":{"allow":["command(ls)"],"deny":["write_file(/example)"]}}"#.utf8)
    try! FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! settings.write(to: settingsURL, options: .atomic)
    defer {
        if let existing { try? existing.write(to: settingsURL, options: .atomic) }
        else { try? FileManager.default.removeItem(at: settingsURL) }
    }
    let args = capture(gemini, invocation) { launch in
        let plugin = launch.directory.appendingPathComponent(".agents/plugins/illuminati")
        let config = (try? Data(contentsOf: plugin.appendingPathComponent("mcp_config.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [String: [String: Any]]] }
        expect(FileManager.default.fileExists(atPath: plugin.appendingPathComponent("plugin.json").path)
               && (config?["mcpServers"]?["illuminati"]?["args"] as? [String])?.first?.hasSuffix("workspace_mcp.py") == true,
               "Gemini: the app's tools are a plugin of the launch folder")
        let file = launch.directory.appendingPathComponent(".agents/hooks.json")
        let data = try! Data(contentsOf: file)
        let hooks = try! JSONSerialization.jsonObject(with: data) as! [String: [String: [[String: Any]]]]
        let preTool = hooks["illuminati-capabilities"]?["PreToolUse"]?.first
        let matcher = preTool?["matcher"] as? String ?? ""
        let handlers = preTool?["hooks"] as? [[String: String]]
        expect(value(launch.arguments, "--add-dir") == launch.directory.path && handlers?.first?["type"] == "command",
               "Gemini: the declared workspace root contains the command hook")
        expect(["search_web", "read_url_content", "run_command"].allSatisfy { matcher.split(separator: "|").contains(Substring($0)) },
               "Gemini: the per-run hook denies search, URL reads and commands")
    }
    let override = Data(value(args, "--settings").utf8)
    let object = (try? JSONSerialization.jsonObject(with: override)) as? [String: [String: [String]]]
    let deny = object?["permissions"]?["deny"] ?? []
    expect(["command(*)", "read_url(*)", "write_file(/example)"].allSatisfy { deny.contains($0) }
           && object?["permissions"]?["allow"] == ["command(ls)", "mcp(illuminati_illuminati/*)"] && (try? Data(contentsOf: settingsURL)) == settings,
           "Gemini: an account with pre-approved commands can launch with session-only deny rules")
    _ = capture(gemini) { launch in
        let dirs = zip(launch.arguments, launch.arguments.dropFirst()).compactMap { $0 == "--add-dir" ? $1 : nil }
        expect(dirs == [launch.directory.path, Answerer.chatDir],
               "Gemini: plain chat keeps its previous workspace next to the hook root")
    }
    expect(value(args, "-p").contains("웹 검색과 웹 페이지 읽기는 이 실행에서 꺼져 있어요.")
           && value(args, "-p").contains("터미널 명령(run_command)은 이 실행에서 막혀 있고"),
           "Gemini: tool guidance reflects both account switches")
}
