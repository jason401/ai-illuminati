import Foundation
import AIAccounts
import AIIntegrations

// The promises of Integrations (AIIntegrations), checked from outside with only its public API: MCP secrets keep their
// chunked Keychain items; an outside MCP tool that is not connected is refused without asking; mcp.json is the host file
// other apps write (AI Face's Connect) and the app only reads: a new server waits switched off, a new key keeps it on with
// its rules and cards, a changed command asks again, the server the old AI Face link ran stays on with its face tools
// allowed once; Codex runs get every configured MCP server switched off. Run with AI_ILLUMINATI_TEST_HOME set to an empty folder (run_mode2.sh). No real Keychain, network or AI Face is used.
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
    let reply = ExternalMCP.shared.call("nothing__tool", [:]) { _, _ in asked = true; return .allowed }
    expect(reply["isError"] as? Bool == true && !asked && ExternalMCP.shared.tools().isEmpty && !ExternalMCP.shared.active,
           "an unknown outside tool is refused without asking")
}

// MARK: mcp.json, the host file: AI Face's Connect writes it, the app only reads it

do {
    let mcp = ExternalMCP.shared
    func wait(_ done: () -> Bool) {
        let deadline = Date().addingTimeInterval(20)
        while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }
    // A stand-in for AI Face's server, in AI Face's folder: refuses a key it does not know, as AI Face does.
    let folder = URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/AI Face")
    try! fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let script = folder.appendingPathComponent("ai_face_mcp.py").path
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
        """.utf8).write(to: URL(fileURLWithPath: script))
    // As AI Face writes the file (integrations.py _json_install): swapped in whole, owner-only.
    let shared = ExternalMCP.sharedFile
    try! fm.createDirectory(at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
    func write(_ servers: [String: Any]) {
        let temporary = shared.deletingLastPathComponent().appendingPathComponent(".mcp-" + UUID().uuidString)
        expect(fm.createFile(atPath: temporary.path, contents: try! JSONSerialization.data(withJSONObject: ["mcpServers": servers]), attributes: [.posixPermissions: 0o600])
               && rename(temporary.path, shared.path) == 0, "mcp.json written")
    }
    func face(_ key: String?, args: [String]? = nil, env: [String: String] = [:]) -> [String: Any] {
        ["command": "/usr/bin/python3", "args": args ?? [script], "env": env.merging(key.map { ["AIFACE_KEY": $0] } ?? [:]) { a, _ in a }]
    }
    let notes = face("good")   // another app's server (the same stand-in)
    // The update: the old link ran mcp.json's AI Face entry (no key yet). It stays approved, its face tools allowed once;
    // the other server waits switched off.
    write(["ai-face": face(nil, env: ["AIFACE_AGENT": "illuminati"]), "notes": notes])
    ExternalMCP.keepRunningServers()
    mcp.start()   // the 30-second timer and the folder watch
    wait { mcp.statusNow["ai-face"]?.state == .failed && mcp.statusNow["notes"]?.waiting == true }
    expect(ExternalMCP.isOn("ai-face") && mcp.statusNow["ai-face"]?.message?.contains("Unknown key") == true, "the approved one runs; no key yet: refused, with the reason")
    expect(!ExternalMCP.isOn("notes") && mcp.statusNow["notes"]?.state == .off && mcp.statusNow["notes"]?.inbox == true, "a new server waits switched off, in the inbox")
    expect(ExternalMCP.knows("notes") && mcp.servers.count == 2 && mcp.servers.allSatisfy(\.shared), "both are known, from mcp.json")
    // AI Face starts and puts its key in: seen by the folder watch (nothing calls refresh), started at once.
    write(["ai-face": face("good"), "notes": notes])
    wait { mcp.statusNow["ai-face"]?.state == .connected }
    let rules = mcp.statusNow["ai-face"]?.rules ?? [:]
    expect(rules["set_expression"] == .allow && rules["mail_messages"] == .allow && rules["calendar_add_event"] == .ask,
           "face tools allowed once at the update, read tools by default, the rest ask")
    mcp.setOn("notes", true)
    wait { mcp.statusNow["notes"]?.state == .connected }
    expect(mcp.statusNow["notes"]?.rules["set_expression"] == .ask, "turned on; another server gets none of AI Face's rules")
    // Connect again in AI Face (a new key, in the arguments or not): the same program, its settings stay.
    mcp.setRule("ai-face", "calendar_add_event", .allow)
    mcp.setUsedByAssistant("ai-face", false)
    let identity = mcp.route("ai-face__set_expression")?.identity
    for args in [[script, "--key", "K1"], [script]] {
        write(["ai-face": face("good", args: args), "notes": notes])
        wait { mcp.servers.first { $0.name == "ai-face" }?.args == args && mcp.statusNow["ai-face"]?.state == .connected && mcp.route("ai-face__set_expression") != nil }
        expect(ExternalMCP.isOn("ai-face") && mcp.statusNow["ai-face"]?.rules["calendar_add_event"] == .allow && !ExternalMCP.usedByAssistant("ai-face")
               && mcp.route("ai-face__set_expression")?.identity == identity, "a new key keeps the switch, rules, Used by and approved cards")
    }
    expect(mcp.servers.first { $0.name == "ai-face" }?.shownCommand == "/usr/bin/python3 " + script, "what runs, as shown")
    expect((try? mcp.remove("ai-face")) == nil && (try? mcp.save(MCPServerEntry(name: "ai-face", command: "/bin/echo"), replacing: "ai-face")) == nil,
           "only the app that wrote it changes or removes it")
    // Another program under the same name: off again, its rules and Used by gone.
    write(["ai-face": face("good", args: [script, "--other"]), "notes": notes])
    wait { mcp.statusNow["ai-face"]?.waiting == true }
    expect(!ExternalMCP.isOn("ai-face") && ExternalMCP.usedByAssistant("ai-face"), "a changed command waits for the user again")
    mcp.setOn("ai-face", true)
    wait { mcp.statusNow["ai-face"]?.state == .connected }
    expect(mcp.statusNow["ai-face"]?.rules["calendar_add_event"] == .ask && mcp.route("ai-face__set_expression")?.identity != identity,
           "turned on: rules from the default, a card approved before does not run on it")
    // Claude desktop's copy of the same server is not offered a second time.
    let desktop = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    try! fm.createDirectory(at: desktop.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data(#"{"mcpServers": {"ai-face": {"command": "/usr/bin/python3", "args": ["x.py"]}, "other": {"command": "/bin/echo"}}}"#.utf8).write(to: desktop)
    expect(ExternalMCP.claudeDesktopServers(existing: mcp.servers).map(\.name) == ["other"], "an mcp.json name is not imported from Claude desktop")
    try! fm.removeItem(at: desktop)
    // Disconnect in AI Face (the entry gone): the server is gone. The app never wrote the file.
    write(["notes": notes])
    let written = try! Data(contentsOf: shared)
    wait { !ExternalMCP.knows("ai-face") && mcp.statusNow["ai-face"] == nil }
    expect(mcp.statusNow["ai-face"] == nil && mcp.route("ai-face__set_expression") == nil && (try! Data(contentsOf: shared)) == written,
           "Disconnect in AI Face removes it; mcp.json is never written")
    try! fm.removeItem(at: shared)
    wait { mcp.servers.isEmpty }
    expect(mcp.servers.isEmpty, "no file, no servers")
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
