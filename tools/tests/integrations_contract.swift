import Foundation
import AIAccounts
import AIIntegrations

// The promises of Integrations (AIIntegrations), checked from outside with only its public API: MCP secrets keep their
// chunked Keychain items; an outside MCP tool that is not connected is refused without asking; a server another app wrote
// into mcp.json (AI Face's) is a plain server that waits switched off; Codex runs get every configured MCP server switched
// off. Run with AI_ILLUMINATI_TEST_HOME set to an empty folder (run_mode2.sh). No real Keychain, network or AI Face is used.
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

// MARK: mcp.json: what another app's Connect wrote is a plain server, off until the user turns it on

do {
    let mcp = ExternalMCP.shared
    func wait(_ done: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }
    let shared = URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("mcp.json")
    try! fm.createDirectory(at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
    let servers: [String: Any] = ["ai-face": ["command": "/bin/sh", "args": ["-c", "exit 0", "--key", "secret"], "env": ["AIFACE_KEY": "k"]],
                                  "notes": ["command": "/bin/sh", "args": ["-c", "exit 0"]]]
    try! JSONSerialization.data(withJSONObject: ["mcpServers": servers]).write(to: shared)
    ExternalMCP.keepRunningServers()   // an update: the AI Face server the app ran before stays on
    expect(ExternalMCP.knows("ai-face") && ExternalMCP.knows("notes"), "mcp.json's servers are known by name")
    mcp.refresh()
    wait { mcp.statusNow["notes"] != nil && mcp.servers.count == 2 }
    expect(mcp.statusNow["notes"]?.state == .off && !ExternalMCP.isOn("notes") && mcp.statusNow["notes"]?.message != nil,
           "a new server from mcp.json waits switched off, saying why")
    expect(ExternalMCP.isOn("ai-face") && mcp.servers.allSatisfy(\.shared), "the one the app ran before stays on; both are shared, not saved")
    expect((try? mcp.remove("notes")) == nil, "only the app that wrote it removes it")
    expect(mcp.servers.first { $0.name == "ai-face" }?.shownCommand == "/bin/sh -c exit 0 --key •••", "a key in its arguments is not shown")
    // Claude desktop's copy of the same server is not offered a second time.
    let desktop = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    try! fm.createDirectory(at: desktop.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data(#"{"mcpServers": {"ai-face": {"command": "/usr/bin/python3", "args": ["x.py"]}, "other": {"command": "/bin/echo"}}}"#.utf8).write(to: desktop)
    expect(ExternalMCP.claudeDesktopServers(existing: mcp.servers).map(\.name) == ["other"], "an mcp.json name is not imported from Claude desktop")
    try! fm.removeItem(at: desktop)
    try! fm.removeItem(at: shared)
    mcp.refresh()
    wait { mcp.statusNow.isEmpty && mcp.servers.isEmpty }
    expect(mcp.statusNow.isEmpty && !ExternalMCP.knows("notes"), "Disconnect in that app (the entry gone): the server is gone")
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
