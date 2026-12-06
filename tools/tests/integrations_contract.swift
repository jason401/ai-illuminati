import Foundation
import AIAccounts
import AIIntegrations

// The promises of Integrations (AIIntegrations), checked from outside with only its public API: MCP secrets keep their
// chunked Keychain items; an outside MCP tool that is not connected is refused without asking; AI Face's link works
// through a fake connection and a missing, switched-off or dying AI Face leaves the rest working. Run with AI_ILLUMINATI_TEST_HOME set to an empty
// folder (run_mode2.sh). No real Keychain, network, socket or AI Face is used: every one of them is a fake here.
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

// MARK: AI Face through a fake connection; a missing, switched-off or dying AI Face

final class FakeFace: FacePipe {
    var isRunning = true
    var answersCalls = true
    var calls: [[String: Any]] = []
    var notes: [String] = []
    func send(_ message: [String: Any]) { notes.append(message["method"] as? String ?? "") }
    func request(_ method: String, _ params: [String: Any], timeout: TimeInterval) -> [String: Any]? {
        guard isRunning else { return nil }
        switch method {
        case "initialize": return ["result": ["protocolVersion": "2025-06-18"]]
        case "tools/list":
            let schema: [String: Any] = ["type": "object", "properties": ["emotion": ["type": "string", "enum": ["happy", "sad"]]]]
            return ["result": ["tools": [["name": "set_expression", "inputSchema": schema], ["name": "calendar_events", "inputSchema": ["type": "object"]]]]]
        default:
            guard answersCalls else { isRunning = false; return nil }   // AI Face quits in the middle of a call
            calls.append(params)
            return ["result": ["content": [["type": "text", "text": "ok"]], "isError": false]]
        }
    }
    func close() { isRunning = false }
}
let faceFolder = URL(fileURLWithPath: home).appendingPathComponent("AI Face")
try! fm.createDirectory(at: faceFolder, withIntermediateDirectories: true)
let script = faceFolder.appendingPathComponent("ai_face_mcp.py")
try! Data("# AI Face's server (never started here)".utf8).write(to: script)
FaceLink.faceFolder = faceFolder.path
FaceLink.file = URL(fileURLWithPath: home).appendingPathComponent("mcp.json")
func connectFace() {
    let entry: [String: Any] = ["mcpServers": ["ai-face": ["command": "/bin/sh", "args": [script.path]]]]
    try! JSONSerialization.data(withJSONObject: entry).write(to: FaceLink.file)
}
// tools() never waits: it starts a missing connection in the background. A call waits for everything before it on the
// link's queue and connects first, so a refused name is the test's way to let the link settle.
func settle(_ face: FaceLink) { face.refresh(); _ = face.call("no_such_tool", [:]) }
do {
    var opened: [FaceLink.Server] = []
    var pipes: [FakeFace] = []
    var reachable = true
    let face = FaceLink(open: { server in
        opened.append(server)
        guard reachable else { return nil }
        let pipe = FakeFace(); pipes.append(pipe); return pipe
    })
    // Not set up: nothing is started, and the reply text is still handled.
    expect(FaceLink.active() == nil && face.tools().isEmpty && opened.isEmpty, "no AI Face before it is connected")
    expect(face.call("set_expression", ["emotion": "happy"])["isError"] as? Bool == true, "a call without AI Face is an error reply, not a wait")
    expect(face.moods().isEmpty && FaceLink.rule(face.moods()).contains("happy, talking, thinking"), "the rule falls back to the usual moods")
    expect(FaceLink.extract("Done.\n<face>happy</face>") == ("Done.", "happy"), "the tag is read without AI Face")
    connectFace()
    expect(FaceLink.active()?.command == "/bin/sh" && FaceLink.active()?.args == [script.path], "AI Face's own server is found")
    settle(face)
    expect(face.tools().compactMap { $0["name"] as? String } == ["set_expression", "calendar_events"] && opened.count == 1,
           "AI Face's tools come through one connection")
    expect(pipes[0].notes == ["notifications/initialized"], "the connection is initialized the MCP way")
    expect(face.moods() == ["happy", "sad"], "the moods come from set_expression")
    face.show("sad"); face.show("furious")
    settle(face)   // same queue: the calls above are done
    expect(pipes[0].calls.count == 1 && (pipes[0].calls[0]["arguments"] as? [String: String]) == ["emotion": "sad"], "a mood AI Face does not offer is dropped")
    expect(face.call("no_such_tool", [:])["isError"] as? Bool == true && pipes[0].calls.count == 1, "a tool AI Face does not list is refused")
    // AI Face quits in the middle of a call: an error reply, the link drops, and the next use connects again.
    pipes[0].answersCalls = false
    let dropped = face.call("calendar_events", [:])
    expect(dropped["isError"] as? Bool == true && ((dropped["content"] as? [[String: Any]])?.first?["text"] as? String) == "AI Face did not answer",
           "a call to a dying AI Face ends with an error reply")
    settle(face)
    expect(face.tools().count == 2 && opened.count == 2 && pipes.count == 2, "the next use connects again")
    // AI Face gone for good (the server cannot start): every use returns at once and nothing is shown.
    pipes[1].isRunning = false
    reachable = false
    let started = Date()
    face.show("happy")
    expect(face.tools().isEmpty && face.moods().isEmpty && face.call("set_expression", ["emotion": "happy"])["isError"] as? Bool == true,
           "with AI Face gone the link offers nothing and refuses calls")
    expect(Date().timeIntervalSince(started) < 5, "and nothing waits on it")
    // Switched off in Settings: not even tried.
    settle(face)   // the background tries started above end before counting
    reachable = true
    let tries = opened.count
    UserDefaults.app.set(["ai-face"], forKey: "mcpOff")
    expect(FaceLink.active() == nil && face.tools().isEmpty && opened.count == tries, "switched off: no connection is tried")
    UserDefaults.app.removeObject(forKey: "mcpOff")
    settle(face)
    expect(FaceLink.active() != nil && face.tools().count == 2, "switched on again")
    try! fm.removeItem(at: FaceLink.file)
    expect(face.tools().isEmpty, "Disconnect in AI Face: no tools at once")
    settle(face)
    expect(pipes.last?.isRunning == false, "Disconnect in AI Face ends the connection")
}

// MARK: Slow AI Face tools (mail_messages takes about 17 s) get the long wait; setup and the face keep the short one

final class SlowFace: FacePipe {
    let lock = NSLock()
    var isRunning = true
    var delay: TimeInterval = 0
    var waits: [String: TimeInterval] = [:]   // method or tool name → the timeout it was given
    let mailStarted = DispatchSemaphore(value: 0)   // only mail_messages: a face request must not count as a mail call
    func send(_ message: [String: Any]) {}
    func request(_ method: String, _ params: [String: Any], timeout: TimeInterval) -> [String: Any]? {
        guard isRunning else { return nil }
        let name = params["name"] as? String ?? method
        lock.withLock { waits[name] = timeout }
        switch method {
        case "initialize": return ["result": [:] as [String: Any]]
        case "tools/list":
            let schema: [String: Any] = ["type": "object", "properties": ["emotion": ["type": "string", "enum": ["happy", "sad"]]]]
            return ["result": ["tools": [["name": "set_expression", "inputSchema": schema], ["name": "mail_messages"], ["name": "show_clock"]]]]
        default:
            if name == "mail_messages" { mailStarted.signal() }
            // Like FaceProcess: past its timeout the request gives up (nil); a slower answer is never seen.
            Thread.sleep(forTimeInterval: min(delay, timeout))
            return delay > timeout ? nil : ["result": ["content": [["type": "text", "text": "mail of \(name)"]], "isError": false]]
        }
    }
    func wait(_ name: String) -> TimeInterval? { lock.withLock { waits[name] } }
    func close() { isRunning = false }
}
do {
    connectFace()
    var pipes: [SlowFace] = []
    // Scaled down 50 times so nothing waits long: quick 0.2 s stands for 10 s, slow 2 s for 100 s.
    let face = FaceLink(open: { _ in let pipe = SlowFace(); pipes.append(pipe); return pipe }, quick: 0.2, slow: 2)
    settle(face)
    expect(pipes.count == 1 && pipes[0].wait("initialize") == 0.2 && pipes[0].wait("tools/list") == 0.2, "setup keeps the short wait")
    expect(FaceLink.slowTools(face.tools()) == ["mail_messages"], "every AI Face tool but the face and the display is slow")
    // (a) An answer later than the short wait still arrives.
    pipes[0].delay = 0.5
    let mail = face.call("mail_messages", ["days": 1])
    expect(mail["isError"] as? Bool == false && (1.9...2).contains(pipes[0].wait("mail_messages") ?? 0) && pipes.count == 1,
           "a mail call slower than the short wait gets its answer and keeps the connection")
    // (b) The face keeps the short wait, also as a tool call; a face that is too slow drops the link as before.
    let expression = face.call("set_expression", ["emotion": "happy"])
    expect(expression["isError"] as? Bool == true && (0.15...0.2).contains(pipes[0].wait("set_expression") ?? 0),
           "set_expression keeps the short wait")
    settle(face)
    expect(pipes.count == 2 && pipes[1].isRunning, "the link connects again after a face that did not answer")
    pipes[1].delay = 0.1
    face.show("sad"); settle(face)
    expect(pipes[1].wait("set_expression") == 0.2, "the face after a reply keeps the short wait")
    // (c) While a slow call runs, the tool list, the moods and the slow names come at once.
    pipes[1].delay = 1.5
    let done = DispatchSemaphore(value: 0)
    var slowReply: [String: Any] = [:]
    DispatchQueue.global().async { slowReply = face.call("mail_messages", [:]); done.signal() }
    expect(pipes[1].mailStarted.wait(timeout: .now() + 2) == .success, "the slow call started")
    let asked = Date()
    let listed = face.tools().count, moods = face.moods(), slow = FaceLink.slowTools(face.tools())
    // Under 1 s, well below the slow call's 1.5 s: a busy Mac (contracts compile beside it) cannot fail it.
    expect(Date().timeIntervalSince(asked) < 1.0 && listed == 3 && moods == ["happy", "sad"] && slow == ["mail_messages"],
           "the tool list does not wait behind a slow call")
    expect(done.wait(timeout: .now() + 5) == .success && slowReply["isError"] as? Bool == false, "and the slow call still ends with its answer")
    // (e) The wait counts from the ask: a call in line behind another gets only what is left of its own wait, and
    // running out in line keeps the link.
    DispatchQueue.global().async { _ = face.call("mail_messages", [:]); done.signal() }
    expect(pipes[1].mailStarted.wait(timeout: .now() + 2) == .success, "the first slow call started")
    let queued = face.call("mail_messages", [:])
    expect(queued["isError"] as? Bool == true && (pipes[1].wait("mail_messages") ?? 2) < 1 && pipes.count == 2 && pipes[1].isRunning,
           "a call in line gets only the rest of its wait and does not drop the link")
    expect(done.wait(timeout: .now() + 5) == .success, "the first call ends")
    try! fm.removeItem(at: FaceLink.file)
    settle(face)
}

print("PASS: integrations contract")
