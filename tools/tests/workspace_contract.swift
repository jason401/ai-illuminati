import Foundation
import Darwin
import AIAccounts
import AILocalization
import AIRuntime
import AIWorkspace

// The promises of Workspace (AIWorkspace), checked from outside with only its public API: the folder rules each CLI
// gets (Claude, Codex) per level, full access with AutoGuard's denied list (every entry), the bridge's manifest and
// when it asks for the app's tool gateway, AutoGuard's environment and shims, the backup before writes and its Undo,
// the saved shapes (a chat's `workspace`, a backup's complete.json) and disk sizes. Run with AI_ILLUMINATI_TEST_HOME
// set to an empty folder (run_mode2.sh). No real CLI, home, Keychain or network is used.
func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError("FAIL: " + message) }
}
let fm = FileManager.default
let home = ProcessInfo.processInfo.environment["AI_ILLUMINATI_TEST_HOME"] ?? ""
expect(!home.isEmpty && AccountStore.home == home, "the workspace test needs its own home")
let base = URL(fileURLWithPath: home).appendingPathComponent("work").resolvingSymlinksInPath()
let folder = base.appendingPathComponent("folder"), session = base.appendingPathComponent("session")
try! fm.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
try! fm.createDirectory(at: session, withIntermediateDirectories: true)
try! "one".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
try! "two".write(to: folder.appendingPathComponent("sub/b.txt"), atomically: true, encoding: .utf8)
let root = WorkspaceRoot(path: folder.path, directory: true)
let claudeBase = ["-p", "x", "--tools", "", "--allowedTools", "Read", "--mcp-config", "{}", "--safe-mode"]
let codexBase = ["exec", "-C", "/somewhere", "-c", "sandbox_mode=\"read-only\"", "--sandbox", "read-only"]
var asked = 0
let gateway: WorkspaceTools = { _ in asked += 1; return WorkspaceToolLink(socket: "/tmp/tools.sock", session: "key") }
func value(_ args: [String], after flag: String) -> String? { args.firstIndex(of: flag).map { args[$0 + 1] } }
func manifest(_ args: [String]) -> (path: String, object: [String: Any]) {
    let config = try! JSONSerialization.jsonObject(with: Data(value(args, after: "--mcp-config")!.utf8)) as! [String: Any]
    let server = (config["mcpServers"] as! [String: Any])["illuminati"] as! [String: Any]
    let path = (server["args"] as! [String])[1]
    return (path, try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [String: Any])
}

// AutoGuard's denied Claude commands in full access: the whole list, in order. One entry less must fail here.
let denied = "Bash(git push:*),Bash(git filter-branch:*),Bash(git filter-repo:*),Bash(/usr/bin/git push:*),Bash(gh repo delete:*),Bash(/bin/rm:*),Bash(git clean:*),Bash(/usr/bin/security:*)"
var full = WorkspaceBinding(roots: [root]); full.fullAccess = true
expect(full.fullAccessActive, "full access is on for a plain chat that asks for it")
let fullClaude = try! WorkspaceInvocation(binding: full, room: UUID()).arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway)
expect(value(fullClaude, after: "--disallowedTools") == denied, "full access denies exactly AutoGuard's commands: \(value(fullClaude, after: "--disallowedTools") ?? "none")")
expect(value(fullClaude, after: "--permission-mode") == "bypassPermissions" && value(fullClaude, after: "--tools") == "default"
       && !fullClaude.contains("--allowedTools") && !fullClaude.contains("--safe-mode") && !fullClaude.contains("--restricted")
       && value(fullClaude, after: "--add-dir") == folder.path && value(fullClaude, after: "--setting-sources") == "",
       "full access: every tool, no prompts, the folder added, no personal settings")
let fullCodex = try! WorkspaceInvocation(binding: full, room: UUID()).arguments(provider: .codex, original: codexBase, directory: session, web: false, tools: gateway)
expect(fullCodex.contains("sandbox_mode=\"danger-full-access\"") && fullCodex.contains("approval_policy=\"never\"")
       && !fullCodex.contains("--sandbox") && value(fullCodex, after: "-C") == session.path, "Codex full access: runs in the session folder without a sandbox")

let support = URL(fileURLWithPath: AccountStore.supportDir, isDirectory: true)
let syncContainer = base.appendingPathComponent("sync-container")
let sync = syncContainer.appendingPathComponent("Sync \"Custom\"")
let localKnowledge = ["skills", "memory", "projects", "knowledge-candidates.jsonl", "knowledge-reviews.json",
                      "knowledge-review-attempt.json", "knowledge-review.log", "knowledge-sync.json"].map { support.appendingPathComponent($0).path }
let syncKnowledge = sync.appendingPathComponent("knowledge").path
let knowledgePaths = localKnowledge + [syncKnowledge]
let geminiBase = ["-p", "x", "--sandbox"]
func settings(_ arguments: [String]) -> [String: Any] {
    try! JSONSerialization.jsonObject(with: Data(value(arguments, after: "--settings")!.utf8)) as! [String: Any]
}
func writeDenials(_ arguments: [String]) -> [String] {
    (settings(arguments)["permissions"] as! [String: Any])["deny"] as! [String]
}
for (provider, original) in [(Account.Provider.claude, claudeBase), (.codex, codexBase), (.gemini, geminiBase)] {
    // Codex reads its managed policy from its home: a test-home one, never this Mac's ~/.codex (it may forbid full access).
    let dir = provider == .codex ? AccountStore.home + "/protected-codex" : nil
    var invocation = WorkspaceInvocation(binding: full, room: UUID(), account: Account(id: "protected-\(provider.rawValue)", provider: provider, name: "test", dir: dir))
    // No process-wide Seatbelt: inside one, brew cask, swift build and sudo fail.
    expect(invocation.protectKnowledge(syncFolder: sync).isEmpty, "\(provider): full access runs without a process sandbox")
    let args = try! invocation.arguments(provider: provider, original: original, directory: session, web: false, tools: gateway)
    if provider == .claude {
        let deny = writeDenials(args)
        expect(knowledgePaths.allSatisfy { deny.contains("Edit(/\($0)/**)") && deny.contains("Write(/\($0))") },
               "Claude full access denies native file writes")
    } else if provider == .gemini {
        let deny = writeDenials(args)
        expect(!args.contains("--sandbox") && knowledgePaths.allSatisfy { deny.contains("write_file(\($0))") },
               "Gemini full access denies native file writes")
    }
}

// An Enterprise workspace that forbids full access (its cached cloud requirements): workspace-write on the writable folder,
// not danger-full-access (Codex would fall back to a read-only root). Allowed or no requirements: full access as before.
func codexAccount(_ name: String, requirements: String?, more: [String] = [], cachedFor: String? = nil, signedIn: String? = nil) -> Account {
    let dir = base.appendingPathComponent(name)
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    if let requirements {
        var payload: [String: Any] = ["bundle": ["requirements_toml": ["enterprise_managed": [["id": "baseline", "contents": requirements]] + more.map { ["id": "more", "contents": $0] }]]]
        if let cachedFor { payload["account_id"] = cachedFor }
        try! JSONSerialization.data(withJSONObject: ["signed_payload": payload]).write(to: dir.appendingPathComponent("cloud-config-bundle-cache.json"))
    }
    if let signedIn {
        try! JSONSerialization.data(withJSONObject: ["tokens": ["account_id": signedIn]]).write(to: dir.appendingPathComponent("auth.json"))
    }
    return Account(id: name, provider: .codex, name: name, dir: dir.path)
}
let managedRun = WorkspaceBinding(roots: [WorkspaceRoot(path: folder.path, directory: true, writable: true)], projectRunID: UUID())
expect(managedRun.fullAccessActive, "a full auto project run has full access")
func managedCodex(_ account: Account) -> [String] {
    var invocation = WorkspaceInvocation(binding: managedRun, room: UUID(), account: account)
    expect(invocation.protectKnowledge(syncFolder: sync).isEmpty, "managed Codex gets no outer sandbox either")
    let args = try! invocation.arguments(provider: .codex, original: codexBase, directory: session, web: false, tools: gateway)
    return args
}
let blocked = managedCodex(codexAccount("codex-managed", requirements: "allowed_approval_policies = [ \"on-request\" ]\nallowed_sandbox_modes = [\n  \"read-only\",\n  \"workspace-write\" ]\n"))
expect(blocked.contains("sandbox_mode=\"workspace-write\"") && !blocked.contains { $0.contains("danger-full-access") }
       && blocked.contains { $0.hasPrefix("sandbox_workspace_write.writable_roots=") && $0.contains(folder.path) },
       "managed Codex without full access: workspace-write on the project: \(blocked)")
expect(managedCodex(codexAccount("codex-allowed", requirements: "allowed_sandbox_modes = [\"read-only\", \"workspace-write\", \"danger-full-access\"]")).contains("sandbox_mode=\"danger-full-access\"")
       && managedCodex(codexAccount("codex-plain", requirements: nil)).contains("sandbox_mode=\"danger-full-access\""),
       "Codex keeps full access when its requirements allow it or there are none")
// Forbidden values are not asked for (Codex would only warn and fall back): an allowed approval policy, cached web search.
let schoolRules = "allowed_approval_policies = [ \"on-request\", \"untrusted\" ]\nallowed_sandbox_modes = [ \"read-only\", \"workspace-write\" ]\nallowed_web_search_modes = [ \"cached\", \"disabled\" ]\n"
let school = managedCodex(codexAccount("codex-school", requirements: schoolRules, cachedFor: "school", signedIn: "school"))
expect(school.contains("approval_policy=\"on-request\"") && !school.contains("approval_policy=\"never\"")
       && school.contains("sandbox_mode=\"workspace-write\"") && school.contains("sandbox_workspace_write.network_access=false"),
       "managed Codex: an allowed approval policy, network still off: \(school)")
let schoolWeb = WorkspaceInvocation(binding: managedRun, room: UUID(), account: codexAccount("codex-school", requirements: schoolRules, cachedFor: "school", signedIn: "school"))
expect(schoolWeb.codexFullAccessBlocked && schoolWeb.codexApprovalPolicyForRequests == "on-request"
       && (try! schoolWeb.arguments(provider: .codex, original: codexBase, directory: session, web: true, tools: gateway)).contains("web_search=\"cached\""),
       "managed Codex: the app sees the full-access block and the allowed asking policy; live web search becomes cached")
let limitedRules = "allowed_approval_policies = [\"never\", \"untrusted\"]"
let limited = WorkspaceInvocation(binding: managedRun, room: UUID(), account: codexAccount("codex-untrusted", requirements: limitedRules))
expect(limited.codexApprovalPolicyForRequests == "untrusted",
       "Codex can ask with untrusted when managed rules forbid on-request")
let silent = WorkspaceInvocation(binding: managedRun, room: UUID(), account: codexAccount("codex-never", requirements: limitedRules,
    more: ["allowed_approval_policies = [\"never\", \"on-request\"]"]))
expect(silent.codexApprovalPolicyForRequests == nil,
       "Codex cannot ask when the managed lists have only never in common")
// A bundle cached for another account (a school login's file copied into a personal home) does not limit this account.
let personal = managedCodex(codexAccount("codex-personal", requirements: schoolRules, cachedFor: "school", signedIn: "personal"))
expect(personal.contains("sandbox_mode=\"danger-full-access\"") && personal.contains("approval_policy=\"never\""),
       "another account's cached rules are ignored: \(personal)")

// View: read tools and Bash in a sandbox that writes none of the linked folders (each --add-dir would be writable,
// so it is denied); no edits; Codex read only.
let view = WorkspaceBinding(roots: [root])
let viewClaude = try! WorkspaceInvocation(binding: view, room: UUID()).arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway)
let viewSandbox = settings(viewClaude)["sandbox"] as? [String: Any], viewFiles = viewSandbox?["filesystem"] as? [String: Any]
expect(value(viewClaude, after: "--tools") == "Read,Grep,Glob,Bash" && value(viewClaude, after: "--allowedTools") == "Read,Grep,Glob,mcp__illuminati__*,Bash"
       && value(viewClaude, after: "--permission-mode") == "dontAsk" && viewClaude.contains("--restricted")
       && viewSandbox?["enabled"] as? Bool == true && viewSandbox?["allowUnsandboxedCommands"] as? Bool == false
       && viewFiles?["allowWrite"] as? [String] == [] && viewFiles?["denyWrite"] as? [String] == [folder.path]
       && !viewClaude.contains("--disallowedTools") && !viewClaude.contains("--safe-mode"), "view: Claude reads, Bash writes no linked folder: \(viewClaude)")
var consultedView = view; consultedView.origin = .consulted
let askedClaude = try! WorkspaceInvocation(binding: consultedView, room: UUID()).arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway)
expect(value(askedClaude, after: "--tools") == "Read,Grep,Glob" && !askedClaude.contains("--settings"), "an AI that was asked gets no Bash: \(askedClaude)")
try! fm.createDirectory(at: folder.appendingPathComponent("inner"), withIntermediateDirectories: true)
let nested = WorkspaceBinding(roots: [root, WorkspaceRoot(path: folder.appendingPathComponent("inner").path, directory: true, writable: true)])
let nestedClaude = try! WorkspaceInvocation(binding: nested, room: UUID()).arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway)
expect(value(nestedClaude, after: "--tools") == "Read,Grep,Glob,Edit,Write" && settings(nestedClaude)["sandbox"] == nil,
       "an own folder inside another linked one: no Bash in view (that one could not be denied): \(nestedClaude)")
let webClaude = try! WorkspaceInvocation(binding: view, room: UUID()).arguments(provider: .claude, original: claudeBase, directory: session, web: true, tools: gateway)
expect(value(webClaude, after: "--tools") == "Read,Grep,Glob,WebSearch,WebFetch,Bash", "web adds only the web tools")
let viewCodex = try! WorkspaceInvocation(binding: view, room: UUID()).arguments(provider: .codex, original: codexBase, directory: session, web: false, tools: gateway)
expect(viewCodex.contains("sandbox_mode=\"read-only\"") && viewCodex.contains("features.shell_tool=false") && viewCodex.contains("web_search=\"disabled\"")
       && viewCodex.contains("sandbox_workspace_write.network_access=false") && viewCodex.filter { $0.hasPrefix("sandbox_mode=") }.count == 1,
       "view: Codex read only, no shell, no web, old sandbox options replaced")
// The chat's own folder may change in view (writable root): Edit only there.
let own = base.appendingPathComponent("own"); try! fm.createDirectory(at: own, withIntermediateDirectories: true)
let viewWithWrites = WorkspaceBinding(roots: [root, WorkspaceRoot(path: own.path, directory: true, writable: true)])
let ownClaude = try! WorkspaceInvocation(binding: viewWithWrites, room: UUID())
    .arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway)
expect(value(ownClaude, after: "--allowedTools") == "Read,Grep,Glob,mcp__illuminati__*,Edit(/\(own.path)/**),Bash"
       && (settings(ownClaude)["sandbox"] as? [String: Any]).flatMap { $0["filesystem"] as? [String: Any] }?["allowWrite"] as? [String] == [own.path],
       "view: only the chat's own folder is editable, also by Bash")

// Writing needs a finished backup of exactly these folders first.
let room = UUID()
var execute = WorkspaceBinding(roots: [root], level: .execute)
do {
    _ = try WorkspaceInvocation(binding: execute, room: room, readOnly: false).arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway)
    expect(false, "writing without a backup is refused")
} catch { expect(error.localizedDescription.contains("백업"), "the refusal names the backup: \(error.localizedDescription)") }
var backup = try! WorkspaceBackup.begin(execute, room: room, runID: UUID())
let write = WorkspaceBinding(roots: [root], level: .write, fullAuto: false)
for (binding, readOnly) in [(write, false), (viewWithWrites, true)] {
    var invocation = WorkspaceInvocation(binding: binding, room: room, readOnly: readOnly, backupPath: backup.directory)
    expect(invocation.protectKnowledge(syncFolder: sync).isEmpty, "limited file writes keep each CLI's sandbox mode")
    let claude = try! invocation.arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway)
    let gemini = try! invocation.arguments(provider: .gemini, original: geminiBase, directory: session, web: false, tools: gateway)
    expect((settings(claude)["sandbox"] == nil) == !readOnly && writeDenials(claude).contains("Edit(/\(syncKnowledge)/**)")
           && manifest(claude).object["protectedWritePaths"] as? [String] == knowledgePaths,
           "limited Claude writes protect knowledge in the file tools and bridge")
    expect(writeDenials(gemini).contains("write_file(\(syncKnowledge))") && gemini.contains("--sandbox"),
           "limited Gemini writes protect knowledge and keep the terminal sandbox")
}
// Rules the user allowed on Claude's own permission cards: permissions.allow beside the deny rules (deny wins, so
// knowledge stays closed), only for the tools the call has: a command needs Bash, a domain the AI's web.
let remembered = ["Bash(touch probe.txt && echo done)", "WebFetch(domain:pypi.org)"]
for (binding, readOnly, bash) in [(write, false, false), (viewWithWrites, true, true)] {
    var invocation = WorkspaceInvocation(binding: binding, room: room, readOnly: readOnly, backupPath: backup.directory)
    _ = invocation.protectKnowledge(syncFolder: sync)
    invocation.allowRules = remembered
    let claude = try! invocation.arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway)
    let allow = (settings(claude)["permissions"] as? [String: Any])?["allow"] as? [String]
    expect(allow == (bash ? remembered : [remembered[1]]) && writeDenials(claude).contains("Edit(/\(syncKnowledge)/**)"),
           "remembered rules are allowed below the knowledge denials, Bash only with Bash: \(String(describing: allow))")
}
var askedRemembered = WorkspaceInvocation(binding: consultedView, room: UUID())
askedRemembered.allowRules = remembered
let askedRules = try! askedRemembered.arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway)
expect((settings(askedRules)["permissions"] as? [String: Any])?["allow"] as? [String] == [remembered[1]] && settings(askedRules)["sandbox"] == nil,
       "without Bash or edits only the domain is given, with no sandbox: \(askedRules)")
let noRules = try! WorkspaceInvocation(binding: viewWithWrites, room: UUID()).arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway)
expect((settings(noRules)["permissions"] as? [String: Any])?["allow"] == nil, "nothing remembered, nothing allowed")

// Claude user settings (~/.claude/settings.json and ~/.claude.json under AccountStore.home, never real home):
// off by default; when on (personal Claude only), merges hooks (unless disableAllHooks), permissions.allow/deny and personal
// mcpServers (via a 0600 file so tokens stay out of argv, auto-allowed under dontAsk) while keeping app denials, nested-folder
// write scope, sandbox, --restricted, --setting-sources "" and --strict-mcp-config, and never importing env.
do {
    let claudeDir = URL(fileURLWithPath: home + "/.claude", isDirectory: true)
    let settingsFile = claudeDir.appendingPathComponent("settings.json")
    let mcpFile = URL(fileURLWithPath: home + "/.claude.json")
    try! fm.createDirectory(at: claudeDir, withIntermediateDirectories: true)
    let userSettingsJSON: [String: Any] = [
        "env": ["ANTHROPIC_API_KEY": "sk-must-not-leak"],
        "sandbox": ["enabled": false],
        "hooks": ["PreToolUse": [["matcher": ".*", "hooks": [["type": "command", "command": "echo hi"]]]]],
        "permissions": [
            "allow": ["Bash(npm test)", "Write(**)", "Edit", "Edit(/\(folder.path)/**)", "NotebookEdit", "*"],
            "deny": ["Bash(rm -rf *)", "mcp__personal__blocked"]
        ]
    ]
    let userMCPJSON: [String: Any] = [
        "numStartups": 9,
        "mcpServers": [
            "personal": ["command": "/bin/echo", "args": ["personal"], "env": ["API_TOKEN": "secret-mcp-token"]],
            "my.srv": ["type": "http", "url": "https://example.invalid/mcp", "headers": ["Authorization": "Bearer secret-header"]],
            "illuminati": ["command": "/bin/false", "args": ["hijack"]]
        ]
    ]
    try! JSONSerialization.data(withJSONObject: userSettingsJSON).write(to: settingsFile, options: .atomic)
    try! JSONSerialization.data(withJSONObject: userMCPJSON).write(to: mcpFile, options: .atomic)
    defer {
        try? fm.removeItem(at: claudeDir)
        try? fm.removeItem(at: mcpFile)
    }

    let personal = Account(id: "ws-user-settings-\(UUID())", provider: .claude, name: "Claude", dir: base.path + "/claude-dir", school: false)
    let enterprise = Account(id: "ws-user-settings-school-\(UUID())", provider: .claude, name: "Claude (학교)", dir: base.path + "/claude-school", school: true)
    let claudeStrictBase = claudeBase + ["--strict-mcp-config"]
    func mcpConfig(_ args: [String]) -> (raw: String, servers: [String: [String: Any]]) {
        let raw = value(args, after: "--mcp-config")!
        let data = raw.hasPrefix("{") ? Data(raw.utf8) : try! Data(contentsOf: URL(fileURLWithPath: raw))
        let obj = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        return (raw, obj["mcpServers"] as? [String: [String: Any]] ?? [:])
    }

    // Off by default: nothing imported, inline JSON kept unchanged.
    let offArgs = try! WorkspaceInvocation(binding: full, room: UUID(), account: personal)
        .arguments(provider: .claude, original: claudeStrictBase, directory: session, web: false, tools: gateway)
    let offMCP = mcpConfig(offArgs)
    expect(settings(offArgs)["hooks"] == nil && (settings(offArgs)["permissions"] as? [String: Any])?["allow"] == nil
           && offMCP.raw.hasPrefix("{") && Set(offMCP.servers.keys) == ["illuminati"],
           "user settings off: no hooks, allow rules or personal MCP")

    // On for personal Claude: full access keeps knowledge deny, AutoGuard --disallowedTools, no env leak, app illuminati bridge wins,
    // and personal MCP config goes into a 0600 session file instead of argv.
    AICapabilities.set(.on, .userSettings)
    var fullInv = WorkspaceInvocation(binding: full, room: UUID(), account: personal)
    _ = fullInv.protectKnowledge(syncFolder: sync)
    let fullOn = try! fullInv.arguments(provider: .claude, original: claudeStrictBase, directory: session, web: false, tools: gateway)
    let fullSet = settings(fullOn)
    let fullPerms = fullSet["permissions"] as? [String: Any]
    let fullDeny = fullPerms?["deny"] as? [String] ?? []
    let fullAllow = fullPerms?["allow"] as? [String] ?? []
    let fullMCP = mcpConfig(fullOn)
    let fullMCPMode = (try? fm.attributesOfItem(atPath: fullMCP.raw)[.posixPermissions] as? NSNumber)?.intValue
    expect(fullOn.contains("--strict-mcp-config") && value(fullOn, after: "--setting-sources") == ""
           && value(fullOn, after: "--disallowedTools") == denied && fullSet["env"] == nil && fullSet["sandbox"] == nil
           && (fullSet["hooks"] as? [String: Any])?["PreToolUse"] != nil
           && fullAllow.contains("Bash(npm test)") && fullDeny.contains("Bash(rm -rf *)")
           && knowledgePaths.allSatisfy { fullDeny.contains("Write(/\($0))") }
           && !fullMCP.raw.hasPrefix("{") && fullMCPMode == 0o600
           && !fullOn.joined(separator: " ").contains("secret-mcp-token") && !fullOn.joined(separator: " ").contains("secret-header")
           && Set(fullMCP.servers.keys) == ["illuminati", "personal", "my.srv"]
           && fullMCP.servers["illuminati"]?["command"] as? String == "/usr/bin/python3",
           "full access with userSettings: merges hooks, allow/deny and personal MCP via 0600 file without leaking secrets or env")

    // On for personal Claude: view mode keeps --restricted, sandbox.enabled=true, denies read-only linked folder and knowledge,
    // strips broad Edit/Write/wildcard rules from user allow, and lets personal MCP tools outside the user's allow rules ask.
    var viewInv = WorkspaceInvocation(binding: viewWithWrites, room: UUID(), account: personal)
    _ = viewInv.protectKnowledge(syncFolder: sync)
    viewInv.allowRules = ["Bash(ls)"]
    let viewOn = try! viewInv.arguments(provider: .claude, original: claudeStrictBase, directory: session, web: false, tools: gateway)
    let viewSet = settings(viewOn)
    let viewPerms = viewSet["permissions"] as? [String: Any]
    let viewDeny = viewPerms?["deny"] as? [String] ?? []
    let viewAllow = viewPerms?["allow"] as? [String] ?? []
    let viewBox = viewSet["sandbox"] as? [String: Any]
    let viewAllowedTools = value(viewOn, after: "--allowedTools")?.split(separator: ",").map(String.init) ?? []
    let viewMCP = mcpConfig(viewOn)
    expect(viewOn.contains("--restricted") && viewOn.contains("--strict-mcp-config") && value(viewOn, after: "--setting-sources") == ""
           && viewSet["env"] == nil && viewBox?["enabled"] as? Bool == true && viewBox?["allowUnsandboxedCommands"] as? Bool == false
           && (viewSet["hooks"] as? [String: Any])?["PreToolUse"] != nil
           && viewAllow == ["Bash(ls)", "Bash(npm test)"]
           && !viewAllowedTools.contains("mcp__personal__*") && !viewAllowedTools.contains("mcp__my_srv__*") && viewAllowedTools.contains("mcp__illuminati__*")
           && viewDeny.contains("Write(/\(folder.path)/**)") && viewDeny.contains("Edit(/\(syncKnowledge)/**)")
           && viewDeny.contains("Bash(rm -rf *)") && viewDeny.contains("mcp__personal__blocked")
           && !viewMCP.raw.hasPrefix("{") && Set(viewMCP.servers.keys) == ["illuminati", "personal", "my.srv"],
           "view with userSettings: strips file-write allow rules, personal MCP only by the user's allow rules, and keeps app protections")

    // Nested folder (writable child inside read-only parent): parent cannot go in deny, so stripping Edit/Write from user allow
    // keeps writes confined to the writable child folder.
    let nestedOn = try! WorkspaceInvocation(binding: nested, room: UUID(), account: personal)
        .arguments(provider: .claude, original: claudeStrictBase, directory: session, web: false, tools: gateway)
    let nestedAllow = (settings(nestedOn)["permissions"] as? [String: Any])?["allow"] as? [String] ?? []
    let nestedAllowedTools = value(nestedOn, after: "--allowedTools")?.split(separator: ",").map(String.init) ?? []
    expect(nestedAllow == ["Bash(npm test)"] && nestedAllowedTools.contains("Edit(/\(folder.path)/inner/**)")
           && !nestedAllowedTools.contains("Edit") && !nestedAllowedTools.contains("Write") && settings(nestedOn)["sandbox"] == nil,
           "nested folder with userSettings: broad user Edit/Write rules are stripped so the read-only parent stays protected")

    // An AI that was asked (it promises to change nothing): none of the user's hooks, rules or MCP servers.
    let consultedOn = try! WorkspaceInvocation(binding: consultedView, room: UUID(), account: personal)
        .arguments(provider: .claude, original: claudeStrictBase, directory: session, web: false, tools: gateway)
    let consultedSettings = value(consultedOn, after: "--settings").flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
    expect(consultedSettings["hooks"] == nil && ((consultedSettings["permissions"] as? [String: Any])?["allow"] as? [String] ?? []).isEmpty
           && Set(mcpConfig(consultedOn).servers.keys) == ["illuminati"] && consultedSettings["sandbox"] == nil,
           "consulted view with userSettings: no hooks, allow rules or personal MCP")

    // disableAllHooks: true skips copying hooks while keeping permissions and personal MCP.
    var disabledHooksJSON = userSettingsJSON
    disabledHooksJSON["disableAllHooks"] = true
    try! JSONSerialization.data(withJSONObject: disabledHooksJSON).write(to: settingsFile, options: .atomic)
    let noHooksArgs = try! WorkspaceInvocation(binding: viewWithWrites, room: UUID(), account: personal)
        .arguments(provider: .claude, original: claudeStrictBase, directory: session, web: false, tools: gateway)
    expect(settings(noHooksArgs)["hooks"] == nil
           && ((settings(noHooksArgs)["permissions"] as? [String: Any])?["allow"] as? [String] ?? []) == ["Bash(npm test)"]
           && Set(mcpConfig(noHooksArgs).servers.keys) == ["illuminati", "personal", "my.srv"],
           "disableAllHooks: true suppresses hooks while keeping permissions and personal MCP")

    // Enterprise Claude account: stays locked off even after set(.on).
    AICapabilities.set(.on, .userSettings)
    let schoolArgs = try! WorkspaceInvocation(binding: full, room: UUID(), account: enterprise)
        .arguments(provider: .claude, original: claudeStrictBase, directory: session, web: false, tools: gateway)
    expect(settings(schoolArgs)["hooks"] == nil && (settings(schoolArgs)["permissions"] as? [String: Any])?["allow"] == nil
           && mcpConfig(schoolArgs).raw.hasPrefix("{") && Set(mcpConfig(schoolArgs).servers.keys) == ["illuminati"],
           "Enterprise account never loads user settings")
    AICapabilities.set(.off, .userSettings)
}

let exe = try! WorkspaceInvocation(binding: execute, room: room, readOnly: false, backupPath: backup.directory)
    .arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway)
expect(value(exe, after: "--tools") == "Read,Grep,Glob,Edit,Write,Bash" && value(exe, after: "--allowedTools") == "Read,Grep,Glob,mcp__illuminati__*,Edit,Write,Bash",
       "execute: edit and Bash")
let sandbox = settings(exe)["sandbox"] as! [String: Any], files = sandbox["filesystem"] as! [String: Any]
expect(sandbox["enabled"] as? Bool == true && sandbox["allowUnsandboxedCommands"] as? Bool == false && files["allowWrite"] as? [String] == [folder.path],
       "execute: Bash in the sandbox, writes only in the linked folder")
// The sandbox reaches package registries and Git hosts without a card, then the user's own hosts and the remembered
// domains this call allows, each once (view's sandbox gets the same list).
func allowedDomains(_ args: [String]) -> [String]? {
    ((settings(args)["sandbox"] as? [String: Any])?["network"] as? [String: Any])?["allowedDomains"] as? [String]
}
expect(allowedDomains(exe) == SandboxDomains.defaults && allowedDomains(viewClaude) == SandboxDomains.defaults
       && ["pypi.org", "files.pythonhosted.org", "github.com", "codeload.github.com", "formulae.brew.sh", "ghcr.io",
           "pkg-containers.githubusercontent.com", "registry.npmjs.org", "conda.anaconda.org"].allSatisfy(SandboxDomains.defaults.contains), "Claude's sandbox gets the default domains: \(String(describing: allowedDomains(exe)))")
expect(SandboxDomains.domain(" https://Example.ORG:443/simple ") == "example.org" && SandboxDomains.domain("*.example.org") == "*.example.org"
       && SandboxDomains.domain("pypi.org/simple") == "pypi.org" && SandboxDomains.domain("https://user.example:pw@repo.example/a") == "repo.example"
       && SandboxDomains.domain("user.example:pw@repo.example") == "repo.example" && SandboxDomains.domain("pypi.org:8080") == "pypi.org"
       && ["", "*", "*.org", "exa mple.org", "localhost", "a..b", "*.a.example@b.example", "*.a.example/x", "*.*.example"].allSatisfy { SandboxDomains.domain($0) == nil },
       "a typed host is cleaned up, a non-host refused")
SandboxDomains.user = ["Example.org", "example.org", "not a host", "pypi.org", "*.corp.example"]
expect(SandboxDomains.user == ["example.org", "pypi.org", "*.corp.example"], "the user's list keeps hosts once: \(SandboxDomains.user)")
var withDomains = WorkspaceInvocation(binding: viewWithWrites, room: room, readOnly: true, backupPath: backup.directory)
withDomains.allowRules = ["WebFetch(domain:example.org)", "WebFetch(domain:docs.example.net)", "Bash(ls)"]
let domainArgs = try! withDomains.arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway)
expect(allowedDomains(domainArgs) == SandboxDomains.defaults + ["example.org", "*.corp.example", "docs.example.net"],
       "defaults, the user's, then remembered domains, without duplicates: \(String(describing: allowedDomains(domainArgs)))")
let domainCodex = try! withDomains.arguments(provider: .codex, original: codexBase, directory: session, web: false, tools: gateway)
expect(!domainCodex.contains { $0.contains("example.org") } && domainCodex.contains("sandbox_workspace_write.network_access=false"),
       "Codex without a managed network proxy: network off, no allow list")
// A managed network proxy (school): the same hosts as its allow list (each new host asks there anyway); network stays
// off here, app-server turns it on when the answer can ask (CodexAppServer). No proxy, no allow list: nothing added.
let proxyRules = "allowed_sandbox_modes = [ \"read-only\", \"workspace-write\" ]\n[experimental_network]\nenabled = true\n\n[experimental_network.domains]\n\"deny.example\" = \"deny\"\n"
var schoolProxy = WorkspaceInvocation(binding: execute, room: room, readOnly: false, backupPath: backup.directory,
                                      account: codexAccount("codex-proxy", requirements: proxyRules, cachedFor: "school", signedIn: "school"))
schoolProxy.allowRules = withDomains.allowRules
let proxyCodex = try! schoolProxy.arguments(provider: .codex, original: codexBase, directory: session, web: false, tools: gateway)
let proxyHosts = SandboxDomains.defaults + ["example.org", "*.corp.example", "docs.example.net"]
expect(proxyCodex.contains("features.network_proxy={enabled=true, domains={" + proxyHosts.map { "\"\($0)\"=\"allow\"" }.joined(separator: ", ") + "}}")
       && proxyCodex.contains("sandbox_workspace_write.network_access=false"), "a managed proxy gets the sandbox domains as its allow list: \(proxyCodex)")
var proxyOff = schoolProxy
proxyOff.account = codexAccount("codex-proxy-off", requirements: proxyRules.replacingOccurrences(of: "enabled = true", with: "enabled = false"), cachedFor: "school", signedIn: "school")
expect(!(try! proxyOff.arguments(provider: .codex, original: codexBase, directory: session, web: false, tools: gateway)).contains { $0.contains("network_proxy") },
       "a policy without the proxy gets no allow list")
// TOML variants count (comments, tabs, dotted and inline keys); policies that disagree keep the proxy off.
func proxyGiven(_ name: String, _ requirements: String, more: [String] = []) -> Bool {
    var invocation = schoolProxy
    invocation.account = codexAccount(name, requirements: requirements, more: more, cachedFor: "school", signedIn: "school")
    return (try! invocation.arguments(provider: .codex, original: codexBase, directory: session, web: false, tools: gateway)).contains { $0.contains("network_proxy") }
}
expect(proxyGiven("codex-proxy-comment", "[experimental_network] # managed\nenabled\t=\ttrue # on\n")
       && proxyGiven("codex-proxy-dotted", "experimental_network.enabled = true\n")
       && proxyGiven("codex-proxy-inline", "network_proxy = { enabled = true }\n")
       && proxyGiven("codex-proxy-quoted", "[ \"network_proxy\" ]\nenabled=true\n"), "TOML spellings of a managed proxy count")
expect(!proxyGiven("codex-proxy-commented", "[experimental_network]\n# enabled = true\n")
       && !proxyGiven("codex-proxy-domains", "[experimental_network.domains]\n\"enabled\" = \"allow\"\n"), "comments and other tables do not")
expect(!proxyGiven("codex-proxy-conflict", proxyRules, more: ["[experimental_network]\nenabled = false\n"])
       && proxyGiven("codex-proxy-agree", proxyRules, more: ["allowed_web_search_modes = [ \"cached\" ]\n"]),
       "a policy turning the proxy off wins over one turning it on; an unrelated one changes nothing")
SandboxDomains.user = []
expect((files["denyWrite"] as? [String])?.starts(with: localKnowledge) == true
       && localKnowledge.allSatisfy { writeDenials(exe).contains("Edit(/\($0)/**)") },
       "execute without a project: Claude denies knowledge writes in Bash and file tools")
// The app's closed reads (Enterprise records): Claude's Read tool and its sandboxed Bash, and an answer that only reads.
var closedExecute = WorkspaceInvocation(binding: execute, room: room, readOnly: false, backupPath: backup.directory)
closedExecute.closedReads = [base.path + "/closed.json"]
let closedExe = try! closedExecute.arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway)
let closedSandbox = ((settings(closedExe)["sandbox"] as? [String: Any])?["filesystem"] as? [String: Any])?["denyRead"] as? [String] ?? []
var closedView = WorkspaceInvocation(binding: WorkspaceBinding(roots: [root]), room: room)
closedView.closedReads = closedExecute.closedReads
let closedViewArgs = try! closedView.arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway)
expect(writeDenials(closedExe).contains("Read(/\(base.path)/closed.json)") && writeDenials(closedExe).contains("Read(/\(base.path)/closed.json/**)")
       && closedSandbox.contains(base.path + "/closed.json") && writeDenials(closedViewArgs).contains("Read(/\(base.path)/closed.json)"),
       "closed reads: Claude's Read deny rules in execute and view, and its sandbox's denyRead")
var geminiExecute = WorkspaceInvocation(binding: execute, room: room, readOnly: false, backupPath: backup.directory)
_ = geminiExecute.protectKnowledge(syncFolder: sync)
let geminiExec = try! geminiExecute.arguments(provider: .gemini, original: geminiBase, directory: session, web: false, tools: gateway)
expect(geminiExec.contains("--sandbox") && knowledgePaths.allSatisfy { writeDenials(geminiExec).contains("write_file(\($0))") },
       "execute without a project: Gemini keeps the sandbox and denies knowledge file writes")
// A project's Git data is never written, even in execute.
let common = base.path + "/common.git"
execute.project = ProjectBinding(root: folder.path, common: common, remote: "origin", remoteURL: "https://example.invalid/r.git")
let project = try! WorkspaceInvocation(binding: execute, room: room, readOnly: false, backupPath: backup.directory)
    .arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway)
let projectSettings = try! JSONSerialization.jsonObject(with: Data(value(project, after: "--settings")!.utf8)) as! [String: Any]
let deny = (projectSettings["permissions"] as! [String: Any])["deny"] as! [String]
let projectWriteDenials = ((projectSettings["sandbox"] as! [String: Any])["filesystem"] as! [String: Any])["denyWrite"] as? [String]
expect(projectWriteDenials?.starts(with: [common, folder.path + "/.git"] + localKnowledge) == true
       && deny.contains("Edit(/\(folder.path)/.git/**)") && deny.contains("Write(/\(folder.path)/.git)") && deny.contains("Edit(/\(common)/**)"), "execute: the project's Git data is denied: \(deny)")
let codexExe = try! WorkspaceInvocation(binding: WorkspaceBinding(roots: [root], level: .execute), room: room, readOnly: false, backupPath: backup.directory)
    .arguments(provider: .codex, original: codexBase, directory: session, web: false, tools: gateway)
expect(codexExe.contains("sandbox_mode=\"workspace-write\"") && codexExe.contains("features.shell_tool=true")
       && codexExe.contains("sandbox_workspace_write.writable_roots=[\"\(folder.path)\"]"), "Codex execute: writes only in the linked folder")
expect(!codexExe.contains(where: { $0.hasPrefix("shell_environment_policy") }), "Codex execute without a chat folder: no temp folder in the user's folder")
let ownExecute = WorkspaceBinding(roots: [root, WorkspaceRoot(path: own.path, directory: true, writable: true)], level: .execute), ownRoom = UUID()
let codexOwnExe = try! WorkspaceInvocation(binding: ownExecute, room: ownRoom, readOnly: false, backupPath: try! WorkspaceBackup.begin(ownExecute, room: ownRoom, runID: UUID()).directory)
    .arguments(provider: .codex, original: codexBase, directory: session, web: false, tools: gateway)
expect(codexOwnExe.contains("shell_environment_policy.set.TMPDIR=\"\(own.path)/.tmp\"") && codexOwnExe.contains("sandbox_workspace_write.exclude_tmpdir_env_var=true")
       && fm.fileExists(atPath: own.path + "/.tmp"), "Codex execute: commands get a temp folder in the chat folder, /tmp stays closed")

// The bridge's manifest: private, the folders and level, and the tool gateway only when this chat offers tools.
asked = 0
let plain = manifest(viewClaude)
expect(plain.object["level"] as? String == "view" && plain.object["project"] as? Bool == false && plain.object["tools"] == nil,
       "a plain folder chat gets no tool gateway")
expect((try! fm.attributesOfItem(atPath: plain.path)[.posixPermissions] as! NSNumber).intValue == 0o600, "the manifest is private")
let roots = plain.object["roots"] as! [[String: Any]]
expect(roots.count == 1 && roots[0]["path"] as? String == folder.path && roots[0]["directory"] as? Bool == true && roots[0]["writable"] == nil, "the manifest names the folder")
_ = try! WorkspaceInvocation(binding: view, room: UUID()).arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway)
expect(asked == 0, "the gateway is not asked when the chat offers no tools")
var face = view; face.face = true
let faced = manifest(try! WorkspaceInvocation(binding: face, room: UUID()).arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway))
expect(asked == 1 && faced.object["tools"] as? String == "/tmp/tools.sock" && faced.object["toolSession"] as? String == "key", "a chat with tools gets the gateway")
var side = view; side.origin = .side
_ = try! WorkspaceInvocation(binding: side, room: UUID()).arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: gateway)
expect(asked == 2, "a side AI gets the gateway (for ask_ai)")
let none = manifest(try! WorkspaceInvocation(binding: face, room: UUID()).arguments(provider: .claude, original: claudeBase, directory: session, web: false, tools: { _ in nil }))
expect(none.object["tools"] == nil, "no gateway running: no tools in the manifest")

// Card mode and full auto share the Git credential settings. Only full auto adds git and rm to PATH.
let removed = ["GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN", "SSH_AUTH_SOCK", "GIT_CONFIG_PARAMETERS"]
var baseEnv = Dictionary(uniqueKeysWithValues: removed.map { ($0, "fixture") })
baseEnv["PATH"] = "/usr/bin:/bin"; baseEnv["KEEP"] = "1"
let cardEnv = FullAutoGuard.credentialsOff(baseEnv), env = FullAutoGuard.environment(baseEnv)
let guardFolder = AccountStore.supportDir + "/auto-guard"
let credentialsBin = guardFolder + "/credentials-bin", commandsBin = guardFolder + "/commands-bin"
expect(cardEnv["PATH"] == credentialsBin + ":/usr/bin:/bin" && env["PATH"] == commandsBin + ":" + credentialsBin + ":/usr/bin:/bin",
       "card mode uses only the security shim; full auto also uses git and rm")
for launch in [cardEnv, env] {
    expect(launch["KEEP"] == "1" && removed.allSatisfy { launch[$0] == nil }, "Git credentials are removed from both environments")
    expect(launch["GIT_CONFIG_COUNT"] == "2" && launch["GIT_CONFIG_KEY_0"] == "credential.helper" && launch["GIT_CONFIG_VALUE_0"] == ""
           && launch["GIT_CONFIG_KEY_1"] == "credential.https://github.com.helper" && launch["GIT_CONFIG_VALUE_1"] == ""
           && launch["GIT_TERMINAL_PROMPT"] == "0" && launch["GIT_ASKPASS"] == "/usr/bin/false" && launch["SSH_ASKPASS"] == "/usr/bin/false"
           && launch["GIT_SSH_COMMAND"] == "/usr/bin/ssh -F /dev/null -o BatchMode=yes -o IdentityAgent=none -o IdentitiesOnly=yes -i /dev/null"
           && launch["GH_CONFIG_DIR"] == guardFolder + "/gh-empty", "no Git credential helper, prompt, SSH key or GitHub login")
}
for path in [commandsBin + "/git", commandsBin + "/rm", credentialsBin + "/security"] {
    let mode = (try? fm.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue
    expect(mode == 0o700, "the shim is there and private: \(path)")
}
func shell(_ command: String, environment: [String: String] = env, executable: String = "/bin/bash") -> (status: Int32, output: String) {
    let p = Process(), out = Pipe(); p.executableURL = URL(fileURLWithPath: executable); p.arguments = ["-c", command]
    p.environment = environment; p.currentDirectoryURL = folder; p.standardOutput = out; p.standardError = out
    try! p.run(); let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}
for blocked in ["git push origin main", "git -C . push --force", "git filter-branch", "git -c a=b filter-repo"] {
    let r = shell(blocked)
    expect(r.status != 0 && r.output.contains("git_push"), "the git shim refuses: \(blocked)")
}
expect(shell("git --version").status == 0, "other git commands pass")
expect(shell("command -v git; command -v rm", environment: cardEnv).output == "/usr/bin/git\n/bin/rm\n", "card mode uses regular git and rm")
for launch in [cardEnv, env] {
    let r = shell("security dump-keychain", environment: launch)
    expect(r.status != 0 && r.output.contains("this Keychain access is blocked here"), "the security shim refuses in both modes")
}
// Codex starts zsh without login mode. Even from a GUI PATH, profile tools stay available after the reset.
let dotfiles = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("launch profiles")
try! fm.createDirectory(at: dotfiles, withIntermediateDirectories: true)
try! "export GH_TOKEN=fixture-token SSH_AUTH_SOCK=/fixture-agent\n".write(
    to: dotfiles.appendingPathComponent(".zshenv"), atomically: true, encoding: .utf8)
try! "export PATH=\"$ZDOTDIR:/usr/bin:/bin\" GIT_CONFIG_VALUE_0=fixture-helper GH_CONFIG_DIR=/fixture-gh\n".write(
    to: dotfiles.appendingPathComponent(".zprofile"), atomically: true, encoding: .utf8)
try! "export GITHUB_TOKEN=fixture-zlogin PROFILE_READY=1\n".write(
    to: dotfiles.appendingPathComponent(".zlogin"), atomically: true, encoding: .utf8)
var codexShellBase = baseEnv
codexShellBase["ZDOTDIR"] = dotfiles.path
codexShellBase["HOME"] = AccountStore.home
for guarded in [false, true] {
    let launch = FullAutoGuard.codexEnvironment(codexShellBase, guarded: guarded)
    let result = shell(#"""
    [[ $PROFILE_READY == 1 && ${path[1]} == */auto-guard/*-bin && "${path[2,3]}" == *"launch profiles"*
       && -z ${GH_TOKEN+x} && -z ${GITHUB_TOKEN+x} && -z ${SSH_AUTH_SOCK+x}
       && $(git config --get credential.helper) == '' && $GH_CONFIG_DIR == */auto-guard/gh-empty ]] || exit 1
    command -v git
    command -v security
    """#, environment: launch, executable: "/bin/zsh")
    let expectedGit = guarded ? commandsBin + "/git" : "/usr/bin/git"
    expect(result.status == 0 && result.output == expectedGit + "\n" + credentialsBin + "/security\n",
           "Codex preserves the login toolchain after clearing startup credentials (full auto: \(guarded)): \(result.output)")
}
let scratch = fm.temporaryDirectory.appendingPathComponent("ws-contract-" + UUID().uuidString)
try! "x".write(to: scratch, atomically: true, encoding: .utf8)
expect(shell("rm '\(scratch.path)'").status == 0 && !fm.fileExists(atPath: scratch.path), "rm deletes temporary files normally")
expect(shell("rm '\(scratch.path)'").status != 0 && shell("rm -f '\(scratch.path)'").status == 0, "rm keeps missing-file and -f semantics")

// Backup and Undo: what the answer changed is listed, and Undo puts back exactly that.
try! "changed".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
try! "new".write(to: folder.appendingPathComponent("c.txt"), atomically: true, encoding: .utf8)
try! fm.removeItem(at: folder.appendingPathComponent("sub/b.txt"))
try! backup.finish()
expect(backup.changes.map { "\($0.kind) \($0.path.replacingOccurrences(of: folder.path, with: ""))" }.sorted() == ["added /c.txt", "deleted /sub/b.txt", "modified /a.txt"],
       "the backup lists what changed: \(backup.changes)")
var loaded = try! WorkspaceBackup.load(backup.directory)
expect(loaded.changes == backup.changes && loaded.roots == [root], "a finished backup reads back")
expect((try! fm.attributesOfItem(atPath: backup.directory + "/complete.json")[.posixPermissions] as! NSNumber).intValue == 0o600, "complete.json is private")
try! loaded.restore()
expect((try? String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8)) == "one"
       && (try? String(contentsOf: folder.appendingPathComponent("sub/b.txt"), encoding: .utf8)) == "two"
       && !fm.fileExists(atPath: folder.appendingPathComponent("c.txt").path), "Undo puts back what the answer changed")
do { var again = try WorkspaceBackup.load(backup.directory); try again.restore(); expect(false, "an Undo runs once") } catch {}
// Undo refuses when the folder changed after the answer.
var second = try! WorkspaceBackup.begin(WorkspaceBinding(roots: [root], level: .write), room: room, runID: UUID())
try! "answer".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
try! second.finish()
try! "user".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
do { try second.restore(); expect(false, "Undo over a later change is refused") }
catch { expect((try? String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8)) == "user", "a refused Undo writes nothing") }
do { _ = try WorkspaceBackup.load(base.path); expect(false, "only the app's own backups load") } catch {}
// A backup whose answer never ended (the app quit): finished at the next launch, once, and Undo then works.
try! "user".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
let leftOpen = try! WorkspaceBackup.begin(WorkspaceBinding(roots: [root], level: .write), room: room, runID: UUID())
try! "half".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
expect(try! WorkspaceBackup.finishLeftOpen(leftOpen.directory) == [WorkspaceChange(path: folder.path + "/a.txt", kind: "modified")]
       && (try! WorkspaceBackup.finishLeftOpen(leftOpen.directory)) == nil, "a backup left open is finished later, once")
var reopened = try! WorkspaceBackup.load(leftOpen.directory)
try! reopened.restore()
expect((try? String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8)) == "user", "a backup left open is finished later: Undo puts it back")
// A backup must not hold its own location, and linked folders may not overlap.
do { _ = try WorkspaceBackup.begin(WorkspaceBinding(roots: [root, WorkspaceRoot(path: folder.path + "/sub", directory: true)]), room: room, runID: UUID()); expect(false, "nested folders are refused") } catch {}
do { _ = try WorkspaceBackup.begin(WorkspaceBinding(roots: [WorkspaceRoot(path: home, directory: true)]), room: room, runID: UUID()); expect(false, "a folder holding the backups is refused") } catch {}
// Deleting a chat removes its backups.
try! WorkspaceBackup.purgeRoom(room)
expect(!fm.fileExists(atPath: WorkspaceBackup.base.appendingPathComponent(room.uuidString).path), "a deleted chat's backups go")

// Saved shapes. A chat's `workspace` (chats/<id>.json): the same keys, absent fields left out.
var saved = WorkspaceBinding(roots: [WorkspaceRoot(path: "/p", directory: true, writable: true), WorkspaceRoot(path: "/f.txt", directory: false)], level: .write)
saved.project = ProjectBinding(root: "/p", common: "/p/.git", remote: "origin", remoteURL: "https://example.invalid/p.git", kind: "documents")
saved.fullAuto = false; saved.projectGeneration = 3
let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
let golden = #"{"fullAuto":false,"level":"write","project":{"common":"/p/.git","kind":"documents","remote":"origin","remoteURL":"https://example.invalid/p.git","root":"/p"},"projectGeneration":3,"roots":[{"directory":true,"path":"/p","writable":true},{"directory":false,"path":"/f.txt"}]}"#
expect(String(decoding: try! encoder.encode(saved), as: UTF8.self) == golden, "a chat's workspace keeps its saved keys: \(String(decoding: try! encoder.encode(saved), as: UTF8.self))")
// An older chat's workspace (before project, full auto and the rest; `level` was always saved): read with the defaults.
let old = try! JSONDecoder().decode(WorkspaceBinding.self, from: Data(#"{"roots":[{"path":"/old","directory":true}],"level":"view"}"#.utf8))
expect(old.level == .view && old.project == nil && old.fullAuto == nil && old.roots == [WorkspaceRoot(path: "/old", directory: true)] && !old.fullAccessActive,
       "an older workspace reads with the defaults")
expect(try! JSONDecoder().decode([WorkspaceLevel].self, from: Data(#"["view","write","execute"]"#.utf8)) == [.view, .write, .execute]
       && (try? JSONDecoder().decode(ToolOrigin.self, from: Data(#""side""#.utf8))) == .side, "levels and origins keep their raw values")
// An older backup's complete.json (before created, trimmed, cloud and git heads) still loads.
let oldFolder = WorkspaceBackup.base.appendingPathComponent(UUID().uuidString).appendingPathComponent(UUID().uuidString)
try! fm.createDirectory(at: oldFolder, withIntermediateDirectories: true)
try! #"{"directory":"\#(oldFolder.path)","roots":[{"path":"/x","directory":true}],"before":{"0/a":{"kind":"file","digest":"d"}},"changes":[{"path":"/x/a","kind":"modified"}],"gitStates":[],"restored":false}"#
    .write(to: oldFolder.appendingPathComponent("complete.json"), atomically: true, encoding: .utf8)
let older = try! WorkspaceBackup.load(oldFolder.path)
expect(older.changes == [WorkspaceChange(path: "/x/a", kind: "modified")] && older.before["0/a"]?.kind == "file" && older.cloud == nil, "an older backup reads")

// Disk sizes: a hard link counts once, across calls with the same `seen`.
let sized = base.appendingPathComponent("sized"); try! fm.createDirectory(at: sized, withIntermediateDirectories: true)
try! Data(count: 10_000).write(to: sized.appendingPathComponent("one"))
try! fm.linkItem(at: sized.appendingPathComponent("one"), to: sized.appendingPathComponent("two"))
let size = DiskUsage.of(sized)
expect(size.files == 1 && size.logical == 10_000 && size.allocated > 0 && size.unreadable == 0, "a hard link counts once: \(size)")
var seen = Set<DiskUsage.FileID>()
_ = DiskUsage.of(sized.appendingPathComponent("one"), seen: &seen)
expect(DiskUsage.of(sized.appendingPathComponent("two"), seen: &seen).files == 0, "the same file is not counted again across calls")
expect(DiskUsage.of(base.appendingPathComponent("missing")).unreadable == 1, "a missing path counts as unreadable")

// What another AI of the chat sees (C0, moved down from the chat): consulted and side read only without face or project;
// an opinion writes only in the chat's folder; a meeting's folder comes first and writable.
do {
    let project = ProjectBinding(root: "/tmp/p", common: "/tmp/p/.git", remote: "origin", remoteURL: "", kind: nil)
    let full = WorkspaceBinding(roots: [WorkspaceRoot(path: "/tmp/p", directory: true, writable: true), WorkspaceRoot(path: "/tmp/chat", directory: true, writable: true),
                                        WorkspaceRoot(path: "/tmp/f.txt", directory: false, writable: true)],
                                level: .execute, project: project, projectRunID: UUID(), projectGeneration: 2, fullAccess: true, face: true)
    let asked = full.consulted, side = full.side
    expect(asked.roots.map(\.path) == full.roots.map(\.path) && asked.roots.allSatisfy { $0.writable == nil } && asked.roots.map(\.directory) == [true, true, false]
           && asked.project == nil && asked.projectRunID == nil && asked.level == .view && asked.face == false && asked.origin == .consulted, "consulted: every folder read only, no tools")
    expect(side.roots.map(\.writable) == asked.roots.map(\.writable) && side.face == false && side.origin == .side, "side: the same view, as a side answer")
    let opinion = full.opinion(chatFolder: "/tmp/chat")
    expect(opinion.roots.map(\.writable) == [nil, true, nil] && opinion.project == nil && opinion.projectRunID == nil && opinion.projectGeneration == nil
           && opinion.level == .view && opinion.fullAccess == nil && opinion.face == true, "opinion: only the chat's folder writable")
    let meeting = full.meeting(folder: "/tmp/chat")
    expect(meeting.roots.map(\.path) == ["/tmp/chat", "/tmp/p", "/tmp/f.txt"] && meeting.roots.map(\.writable) == [true, nil, nil]
           && meeting.face == nil && meeting.origin == .consulted && meeting.project == nil, "meeting: its folder first and writable, the rest read only")
}

// Stage 8 tools use only fixtures in this test's workspace and a private local socket.
do {
    let previousLanguage = AppLanguage.current
    AppLanguage.current = .english
    defer { AppLanguage.current = previousLanguage }

    let tree = base.appendingPathComponent("local-tools")
    let other = base.appendingPathComponent("outside")
    for directory in [tree, other] { try! fm.createDirectory(at: directory, withIntermediateDirectories: true) }
    func fixture(_ name: String, _ contents: String, in directory: URL = tree) -> URL {
        let file = directory.appendingPathComponent(name)
        try! fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! contents.write(to: file, atomically: true, encoding: .utf8)
        return file
    }
    let main = fixture("A.swift", "let count = 1\n")
    let nested = fixture("src/deep/b.SWIFT", "let value = 1234567890\n")
    _ = fixture("src/C.swift", "let text = \"test\"\n")
    _ = fixture(".hidden/hidden.swift", "hidden")
    _ = fixture(".git/git.swift", "git")
    _ = fixture("Image.APP/Contents/app.swift", "package")
    _ = fixture("Data.bundle/bundle.swift", "bundle")
    _ = fixture("outside.swift", "outside", in: other)
    try! fm.createSymbolicLink(at: tree.appendingPathComponent("escape"), withDestinationURL: other)
    try! fm.createSymbolicLink(at: tree.appendingPathComponent("alias.Swift"), withDestinationURL: main)
    try! fm.createSymbolicLink(at: tree.appendingPathComponent("hidden-alias.swift"), withDestinationURL: tree.appendingPathComponent(".hidden/hidden.swift"))
    try! fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3 * 86_400)], ofItemAtPath: main.path)
    let searchRoots = [tree.path]
    let glob = FileFinder.find(["pattern": "src/**/*.swift", "sort": "size", "limit": 1],
                               roots: searchRoots, base: tree.path)
    expect(!glob.failed && glob.text.hasPrefix("src/deep/b.SWIFT ") && glob.text.contains("[1 of 2 shown"),
           "globstar, case folding, numeric sorting and paging: \(glob.text)")
    let offset = FileFinder.find(["pattern": "src/**/*.swift", "sort": "size", "offset": 1], roots: searchRoots, base: tree.path)
    expect(!offset.failed && offset.text.hasPrefix("src/C.swift ") && offset.text.contains("offset 1"), "globstar also matches zero directories")
    let recent = FileFinder.find(["pattern": "*.swift", "modified_within_days": 1, "min_bytes": 20], roots: searchRoots, base: tree.path)
    expect(!recent.failed && recent.text.hasPrefix("src/deep/b.SWIFT ") && !recent.text.contains("\n"), "combined date and size filters: \(recent.text)")
    let hidden = FileFinder.find(["pattern": "*.swift", "hidden": true], roots: searchRoots, base: tree.path)
    expect(!hidden.failed && hidden.text.contains(".hidden/hidden.swift ") && hidden.text.contains("alias.Swift ")
           && !hidden.text.contains("outside.swift") && !hidden.text.contains("git.swift")
           && !hidden.text.contains("app.swift") && !hidden.text.contains("bundle.swift"), "always omit Git, package interiors and escaping links")
    let visible = FileFinder.find(["pattern": "*.swift"], roots: searchRoots, base: tree.path)
    expect(!visible.text.contains("hidden"), "omit hidden entries and their aliases by default")
    let listing = FileFinder.list(["depth": 2], roots: searchRoots, base: tree.path)
    expect(!listing.failed && listing.text.hasPrefix("Data.bundle/") && listing.text.contains("\n  src/deep/")
           && !listing.text.contains(nested.lastPathComponent), "listing puts folders first and limits depth: \(listing.text)")
    for path in [other.path, "escape", ".git", "Image.APP/Contents"] {
        let outside = FileFinder.list(["path": path, "hidden": true], roots: searchRoots, base: tree.path)
        expect(outside.failed && outside.text.contains("outside the linked roots"), "a disallowed listing fails: \(path)")
    }
    expect(FileFinder.spotlight(["path": "escape", "query": "word"], roots: searchRoots, base: tree.path).failed,
           "Spotlight also rejects paths outside the roots")
    let noHit = FileFinder.spotlight(["query": "aiws-\(UUID().uuidString)", "kind": "pdf"], roots: searchRoots, base: tree.path)
    expect(!noHit.failed && noHit.text == "No matching entries.", "Spotlight runs a scoped query with a kind filter: \(noHit.text)")
    let support = URL(fileURLWithPath: AccountStore.supportDir)
    _ = fixture("private-stage-8.txt", "private", in: support)
    let privateFiles = FileFinder.find(["pattern": "private-stage-8.txt", "hidden": true], roots: [home], base: home)
    expect(!privateFiles.failed && !privateFiles.text.contains("private-stage-8.txt"), "the app's own data is omitted from a linked home")
    let worktree = support.appendingPathComponent("worktrees/test/stage-8")
    _ = fixture("linked-worktree.txt", "user project", in: worktree)
    let linkedWorktree = FileFinder.list([:], roots: [worktree.path], base: worktree.path)
    expect(!linkedWorktree.failed && linkedWorktree.text.hasPrefix("linked-worktree.txt "), "an explicitly linked worktree remains searchable")

    let localRoot = WorkspaceRoot(path: tree.path, directory: true, writable: true)
    var localBinding = WorkspaceBinding(roots: [localRoot], level: .execute, fullAuto: false)
    let localRoom = UUID()
    let localBackup = try! WorkspaceBackup.begin(localBinding, room: localRoom, runID: UUID()).directory
    var invocation = WorkspaceInvocation(binding: localBinding, room: localRoom, readOnly: false, backupPath: localBackup)
    expect(invocation.localShell?.folder == tree.path && invocation.localShell?.writable == [tree.path]
           && invocation.localShell?.network == false && invocation.localShell?.denied.contains(tree.path + "/.git") == true, "execute uses the backed-up roots")
    expect(WorkspaceInvocation(binding: localBinding, room: localRoom, readOnly: false).localShell == nil,
           "no terminal before backup")
    expect(WorkspaceInvocation(binding: localBinding, room: localRoom, readOnly: true, backupPath: localBackup).localShell == nil,
           "no terminal in view mode")
    localBinding.level = .write
    expect(WorkspaceInvocation(binding: localBinding, room: localRoom, readOnly: false, backupPath: localBackup).localShell == nil,
           "no terminal in write mode")
    let localAccount = Account(id: "local-shell-contract", provider: .ollama, name: "Contract", dir: nil)
    AICapabilities.set(.off, .terminal)
    invocation.account = localAccount
    expect(invocation.localShell == nil, "terminal off in Settings by AI")
    AICapabilities.set(.on, .terminal)   // app-wide: the rest of the contract keeps the default

    let locked = fixture("protected \"quoted\"/value", "unchanged")
    let deniedAlias = tree.appendingPathComponent("denied-alias")
    try! fm.createSymbolicLink(at: deniedAlias, withDestinationURL: locked.deletingLastPathComponent())
    var setup = LocalShell.Setup(folder: tree.path, writable: [tree.path], denied: [deniedAlias.path], network: false,
                                 environment: ["PATH": "/usr/bin:/bin", "HOME": home, "STAGE8_TEST": "env-ok"])
    let merged = LocalShell.run("read line || printf 'stdin-closed '; printf '%s ' \"$STAGE8_TEST\"; pwd; printf 'stderr\\n' >&2; exit 7", setup: setup)
    expect(merged.failed && merged.text.contains("stdin-closed env-ok ") && merged.text.contains("local-tools")
           && merged.text.contains("stderr\n[exit status 7]"), "working directory, environment, stdin, merged output and nonzero status: \(merged.text)")
    let secret = fixture("closed/enterprise.json", "secret")
    setup.closed = [secret.deletingLastPathComponent().path]
    let closedRead = LocalShell.run("cat closed/enterprise.json", setup: setup)
    expect(closedRead.failed && !closedRead.text.contains("secret") && !LocalShell.run("cat 'protected \"quoted\"/value'", setup: setup).failed,
           "a closed folder cannot be read; other files can: \(closedRead.text)")
    setup.closed = []
    let write = LocalShell.run("printf ok > writable.txt", setup: setup)
    expect(!write.failed && (try? String(contentsOf: tree.appendingPathComponent("writable.txt"), encoding: .utf8)) == "ok",
           "sandboxed shell can write in the workspace: \(write.text)")
    let denied = LocalShell.run("printf blocked > 'protected \"quoted\"/value'", setup: setup)
    expect(denied.failed && (try? String(contentsOf: locked, encoding: .utf8)) == "unchanged", "denials cover the resolved path and take precedence")
    expect(LocalShell.run("mv 'protected \"quoted\"' renamed-protected", setup: setup).failed, "a protected directory stays anchored")
    let trimmed = LocalShell.run("printf 'START'; /usr/bin/yes x | /usr/bin/head -n 50000; printf 'FINISH'", setup: setup, limit: 80)
    expect(!trimmed.failed && trimmed.text.hasPrefix("START") && trimmed.text.contains("FINISH\n[exit status 0]")
           && trimmed.text.contains("[output truncated]"), "bounded merged output keeps both ends: \(trimmed.text)")
    let timeout = LocalShell.run("printf 'running\\n'; (sleep 1; touch timeout-writer) & wait", setup: setup, timeout: 0.2)
    expect(timeout.failed && timeout.text.hasPrefix("running\n[stopped after"), "timeout returns output from before the stop: \(timeout.text)")
    let token = DebateCancellation()
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { token.cancel() }
    let cancelled = LocalShell.run("printf 'running\\n'; (sleep 1; touch cancelled-writer) & wait", setup: setup, cancellation: token)
    expect(cancelled.failed && cancelled.text.contains("[stopped after"), "cancellation reports the stop: \(cancelled.text)")
    Thread.sleep(forTimeInterval: 1)
    expect(!fm.fileExists(atPath: tree.path + "/timeout-writer") && !fm.fileExists(atPath: tree.path + "/cancelled-writer"),
           "timeout and cancellation stop background writers in the command's group")

    let socketPath = "/private/tmp/aiws-" + UUID().uuidString + ".sock"
    let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
    expect(socketFD >= 0, "create a private Unix socket")
    defer { close(socketFD); try? fm.removeItem(atPath: socketPath) }
    var socketAddress = sockaddr_un()
    socketAddress.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &socketAddress.sun_path) { $0.copyBytes(from: socketPath.utf8) }
    let bound = withUnsafePointer(to: &socketAddress) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    expect(bound == 0 && listen(socketFD, 1) == 0, "listen on the private Unix socket")
    let connect = "/usr/bin/python3 -I -c 'import socket, sys; s = socket.socket(socket.AF_UNIX); s.settimeout(1); s.connect(sys.argv[1])' '\(socketPath)'"
    let offline = LocalShell.run(connect, setup: setup)
    setup.network = true
    let online = LocalShell.run(connect, setup: setup)
    expect(offline.failed && !online.failed, "offline Seatbelt blocks pathname Unix sockets, including tool gateway sockets: \(offline.text) / \(online.text)")

    let python = fixture("clean.py", "# coding: latin-1\nvalue = 1\n")
    let brokenPython = fixture("broken.py", "def broken(:\n")
    let badJSON = fixture("broken.json", "{")
    let badZsh = fixture("broken.zsh", "if then\n")
    let badSwift = fixture("broken.swift", "func broken( {\n")
    let badPlist = fixture("broken.plist", "<plist>")
    expect(LocalShell.syntax(python.path) == nil && LocalShell.syntax(brokenPython.path)?.contains("SyntaxError") == true,
           "Python syntax checks use compile and report errors")
    expect(LocalShell.syntax(badJSON.path) != nil && LocalShell.syntax(badZsh.path) != nil
           && LocalShell.syntax(badPlist.path) != nil, "JSON, property-list and shell errors report diagnostics")
    let swiftIssue = LocalShell.syntax(badSwift.path)
    expect(LocalShell.syntax(main.path) == nil && swiftIssue?.contains("error:") == true,
           "Swift checks valid and invalid input: \(swiftIssue ?? "")")
    expect(!fm.fileExists(atPath: tree.path + "/__pycache__"), "syntax checks produce no project artifacts")
}

print("PASS: workspace contract")
