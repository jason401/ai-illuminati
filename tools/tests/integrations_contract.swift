import Foundation
import AIAccounts
import AIIntegrations

// The promises of Integrations (AIIntegrations), checked from outside with only its public API: MCP secrets keep their
// chunked Keychain items; an outside MCP tool that is not connected is refused without asking; AI Face is a server the
// user adds by pasting its entry (mcp.json, which its old button wrote, is not read; the same name pasted again replaces
// it and keeps its rules; a refused key is a failure with the server's words); Codex runs get every configured MCP server
// switched off. Run with AI_ILLUMINATI_TEST_HOME set to an empty folder (run_mode2.sh). No real Keychain, network or AI Face is used.
func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError("FAIL: " + message) }
}
let home = ProcessInfo.processInfo.environment["AI_ILLUMINATI_TEST_HOME"] ?? ""
expect(!home.isEmpty && AccountStore.home == home, "the integrations test needs its own home")
let fm = FileManager.default

// MARK: A fake /usr/bin/security (the same commands and input line the real one gets)

final class FakeSecurity {
    var items: [String: Data] = [:]   // "service|account" → stored value
    var lines: [String] = []
    func key(_ service: String, _ account: String) -> String { service + "|" + account }
    func run(_ args: [String], _ input: Data?) throws -> (Int32, Data) {
        switch args.first {
        case "find-generic-password":
            guard let value = items[key(args[2], args[4])] else { return (44, Data()) }
            return (0, value + Data([10]))
        case "delete-generic-password":
            items[key(args[2], args[4])] = nil
            return (0, Data())
        case "-i":
            let line = String(decoding: input ?? Data(), as: UTF8.self)
            lines.append(line)
            let pattern = try! NSRegularExpression(pattern: #"^add-generic-password -U -s "([^"]+)" -a "?([^" ]+?)"? -w (\S+)\n$"#)
            guard let m = pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return (1, Data()) }
            let part = { (i: Int) in String(line[Range(m.range(at: i), in: line)!]) }
            items[key(part(1), part(2))] = Data(part(3).utf8)
            return (0, Data())
        default: return (1, Data())
        }
    }
}

// MARK: MCP secrets keep their Keychain items (numbered chunks, item 0 last)

do {
    let security = FakeSecurity()
    let long = String(repeating: "token-", count: 1200)
    try! MCPKeychain(run: security.run).set("oauth.srv", long)
    let head = String(decoding: security.items[security.key("AI Illuminati MCP", "oauth.srv#0")] ?? Data(), as: UTF8.self)
    expect(head.hasPrefix("v1:4:") && security.items.count == 4 && security.lines.last?.contains("-a \"oauth.srv#0\"") == true,
           "a long secret is split over numbered items, the first written last")
    expect(MCPKeychain(run: security.run).get("oauth.srv") == long, "and read back whole")
    try! MCPKeychain(run: security.run).set("oauth.srv", nil)
    expect(security.items.isEmpty, "removing it removes every chunk")
}

// MARK: Outside MCP: a tool that is not connected is refused, nothing is asked

do {
    var asked = false
    let reply = ExternalMCP.shared.call("nothing__tool", [:]) { _, _ in asked = true; return true }
    expect(reply["isError"] as? Bool == true && !asked && ExternalMCP.shared.tools().isEmpty && !ExternalMCP.shared.active,
           "an unknown outside tool is refused without asking")
}

// MARK: AI Face: a pasted server like any other; mcp.json is not read

do {
    let mcp = ExternalMCP.shared
    func wait(_ done: () -> Bool) {
        let deadline = Date().addingTimeInterval(20)
        while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }
    // A stand-in for AI Face's server: refuses a key it does not know, as AI Face does.
    let script = URL(fileURLWithPath: home).appendingPathComponent("face.py")
    try! Data("""
        import json, os, sys
        for line in sys.stdin:
            m = json.loads(line)
            if 'id' not in m: continue
            if m['method'] == 'initialize' and os.environ.get('AIFACE_KEY') != 'good':
                o = {'error': {'code': -32001, 'message': 'Unknown key'}}
            elif m['method'] == 'initialize': o = {'result': {'protocolVersion': '2025-06-18', 'capabilities': {'tools': {}}, 'serverInfo': {'name': 'f'}}}
            elif m['method'] == 'tools/list':
                o = {'result': {'tools': [{'name': 'set_expression', 'inputSchema': {'type': 'object'}},
                                          {'name': 'mail_messages', 'inputSchema': {'type': 'object'}, 'annotations': {'readOnlyHint': True}},
                                          {'name': 'calendar_add_event', 'inputSchema': {'type': 'object'}}]}}
            else: o = {'error': {'code': -32601, 'message': 'no'}}
            o.update({'jsonrpc': '2.0', 'id': m['id']})
            print(json.dumps(o), flush=True)
        """.utf8).write(to: script)
    func entry(_ key: String) -> MCPServerEntry {
        let pasted = MCPServerEntry.parse(#"{"mcpServers":{"ai-face":{"command":"/usr/bin/python3","args":["\#(script.path)"],"env":{"AIFACE_KEY":"\#(key)"}}}}"#)
        expect(pasted.count == 1 && pasted[0].name == "ai-face", "AI Face's Connect another app… entry pastes as one server")
        return pasted[0]
    }
    // The update: an old mcp.json with AI Face's entry (no key) and another server. Neither runs.
    let shared = URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("mcp.json")
    try! fm.createDirectory(at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
    let servers: [String: Any] = ["ai-face": ["command": "/usr/bin/python3", "args": [script.path], "env": ["AIFACE_AGENT": "illuminati"]],
                                  "notes": ["command": "/bin/sh", "args": ["-c", "exit 0"]]]
    try! JSONSerialization.data(withJSONObject: ["mcpServers": servers]).write(to: shared)
    ExternalMCP.stopReadingSharedFile()
    mcp.refresh()
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))   // one refresh round
    expect(!ExternalMCP.knows("ai-face") && !ExternalMCP.knows("notes") && mcp.servers.isEmpty && mcp.statusNow.isEmpty, "mcp.json's servers are not run")
    expect(ExternalMCP.addAgain == ["ai-face"], "the user is asked to add ai-face again")
    // Pasted with a key AI Face refuses: a failure that shows the server's words.
    try! mcp.save(entry("old"))
    expect(ExternalMCP.addAgain.isEmpty, "adding it ends the request")
    wait { mcp.statusNow["ai-face"]?.state == .failed }
    expect(mcp.statusNow["ai-face"]?.state == .failed && mcp.statusNow["ai-face"]?.message?.contains("Unknown key") == true, "a refused key: failed, with the reason")
    // Connect another app… again, pasted under the same name: replaced (the editor asks first), rules from the update kept.
    expect((try? mcp.save(entry("good"))) == nil, "a new server of a taken name is refused")
    try! mcp.save(entry("good"), replacing: "ai-face")
    wait { mcp.statusNow["ai-face"]?.state == .connected }
    let rules = mcp.statusNow["ai-face"]?.rules ?? [:]
    expect(rules["set_expression"] == .allow && rules["mail_messages"] == .allow && rules["calendar_add_event"] == .ask,
           "face tools allowed once at the update, read tools by default, the rest ask")
    mcp.setRule("ai-face", "calendar_add_event", .allow)
    mcp.setUsedByAssistant("ai-face", false)
    let identity = mcp.route("ai-face__set_expression")?.identity
    var again = entry("good"); again.env["EXTRA"] = "1"
    try! mcp.save(again, replacing: "ai-face")
    wait { mcp.statusNow["ai-face"]?.state == .connected && mcp.servers.first?.env["EXTRA"] == "1" }
    expect(mcp.statusNow["ai-face"]?.rules["calendar_add_event"] == .allow && !ExternalMCP.usedByAssistant("ai-face") && ExternalMCP.isOn("ai-face"),
           "replaced again: the switch, rules and Used by stay")
    expect(identity != nil && mcp.route("ai-face__set_expression")?.identity == identity, "the key is in the environment: an approved card still runs")
    expect(mcp.servers.first?.shownCommand == "/usr/bin/python3 " + script.path, "what runs, as shown")
    // Claude desktop's copy of the same server is not offered a second time.
    let desktop = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    try! fm.createDirectory(at: desktop.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data(#"{"mcpServers": {"ai-face": {"command": "/usr/bin/python3", "args": ["x.py"]}, "other": {"command": "/bin/echo"}}}"#.utf8).write(to: desktop)
    expect(ExternalMCP.claudeDesktopServers(existing: mcp.servers).map(\.name) == ["other"], "a saved name is not imported from Claude desktop")
    try! fm.removeItem(at: desktop)
    mcp.setUsedByAssistant("ai-face", true)
    try! mcp.remove("ai-face")
    mcp.refresh()
    wait { mcp.statusNow.isEmpty && mcp.servers.isEmpty }
    expect(mcp.statusNow.isEmpty && !ExternalMCP.knows("ai-face"), "Delete: the server is gone")
    try! fm.removeItem(at: shared)
    mcp.stopAll()
}

// MARK: Codex runs: every configured MCP server is switched off (the app's gateway has the rules), the app's bridge excepted

do {
    let codex = URL(fileURLWithPath: home).appendingPathComponent("codex-home")
    try! fm.createDirectory(at: codex, withIntermediateDirectories: true)
    try! """
    [mcp_servers.ai-face]
    command = "x"
    [mcp_servers.ai-face.env]
    AIFACE_AGENT = "gpt"
    [mcp_servers."matlab"]
    command = "y"
    [mcp_servers.illuminati]
    command = "z"
    """.write(to: codex.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
    expect(CodexMCP.off(Account(id: "codex-c", provider: .codex, name: "c", dir: codex.path))
           == ["-c", "mcp_servers.ai-face.enabled=false", "-c", "mcp_servers.matlab.enabled=false"], "every configured server, once each, but the app's own")
}

print("PASS: integrations contract")
