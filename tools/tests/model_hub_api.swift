import Foundation
import Darwin
@testable import AIAccounts
import AILocalization
import AIModels
@testable import AIRuntime
@testable import AIProjects

// Phase 1 app-level tests for ModelHub API (ModelHubApp.swift):
// - SealedSettings persistence & tamper fail-closed for "modelHubClients" + AutoApproval.floor
// - First-time connection approval card with neverAuto=true (not auto-approved even when scope=.all, wait=0)
// - Issued 256-bit token stored only as SHA-256 hash; valid reconnect without card; wrong token rejected without card
// - Revoking disconnects active socket immediately and rejects subsequent requests
// - TokenStatsModel.kindName formats "external:<clientId>" with client display name
func testModelHubAPI() {
    // 1. Floor rule protects modelHubClients against defaults write/delete outside the app.
    for cmd in [
        "defaults write local.aiilluminati modelHubClients '[]'",
        "defaults delete local.aiilluminati modelHubClients"
    ] {
        expect(AutoApproval.floor(cmd) && AutoApproval.userOnly(cmd), "floor protects modelHubClients: \(cmd)")
    }

    // Work off the main thread while the main thread keeps running, as in the app (a socket thread's write of the
    // sealed list waits for the main thread).
    func pumped<T>(_ seconds: TimeInterval = 10, _ work: @escaping () -> T) -> T? {
        var out: T?
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { out = work(); done.signal() }
        let end = Date().addingTimeInterval(seconds)
        while done.wait(timeout: .now()) == .timedOut {
            if Date() > end { return nil }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return out
    }

    // 2. SealedSettings store, neverAuto approval card, token issuance & verification.
    let store = ModelHubClientsStore()
    defer {
        SealedSettings.set(nil, forKey: ModelHubClientsStore.settingsKey)
        AutoApproval.stop()
        AutoApproval.setScope(.safe)
        AutoApproval.setWait(300)
    }

    // Turn on aggressive auto-approval (scope .all, wait 0) to verify neverAuto=true is never bypassed!
    AutoApproval.setScope(.all)
    AutoApproval.setWait(0)
    AutoApproval.start(3600)
    expect(AutoApproval.active(), "auto-approval active for neverAuto check")

    let peer = ModelHubPeer(pid: getpid(), uid: geteuid(), bundleID: "org.example.viewer",
                            signingCertSHA256: String(repeating: "ab", count: 32))
    var seenCard: ProjectApproval?
    store.askApproval = { req, _, _ in
        seenCard = req
        // Also verify AutoApproval.at(req) is nil because neverAuto == true!
        expect(req.neverAuto && !req.autoApprove && AutoApproval.at(req) == nil,
               "ModelHub external app card must be neverAuto even under scope .all wait 0")
        return .allowed
    }

    let first = store.authenticate(peer: peer, appName: "Viewer", token: nil, cancel: RunCancellation())
    var issuedToken = ""
    var clientID = ""
    switch first {
    case .approved(let client, let token):
        expect(token != nil && token!.count == 64, "first approval issues a 256-bit hex token")
        expect(client.displayName == "Viewer" && client.bundleID == peer.bundleID, "client metadata pinned")
        expect(client.tokenHash == ModelHubCrypto.sha256Hex(token!), "stored hash matches issued token")
        expect(client.tokenHash != token!, "raw token is never stored as tokenHash")
        issuedToken = token!
        clientID = client.id
    case .denied(let code, let msg):
        expect(false, "expected approval, got denied(\(code), \(msg))")
    }
    expect(seenCard != nil, "first connection showed approval card")

    // Verify raw token does not appear anywhere in UserDefaults.
    let savedRaw = UserDefaults.app.string(forKey: ModelHubClientsStore.settingsKey) ?? ""
    expect(!savedRaw.contains(issuedToken) && savedRaw.contains(ModelHubCrypto.sha256Hex(issuedToken)),
           "raw token is not persisted in UserDefaults; only its SHA-256 hash is sealed")

    // Reconnect with valid token -> approved without showing card.
    seenCard = nil
    switch store.authenticate(peer: peer, appName: "Viewer", token: issuedToken, cancel: RunCancellation()) {
    case .approved(let client, let token):
        expect(client.id == clientID && token == nil && seenCard == nil, "valid token authenticates without card")
    case .denied(let code, let msg):
        expect(false, "valid token should authenticate: \(code) \(msg)")
    }

    // Wrong token -> denied immediately WITHOUT showing an approval card.
    seenCard = nil
    switch store.authenticate(peer: peer, appName: "Viewer", token: String(repeating: "00", count: 32), cancel: RunCancellation()) {
    case .denied(let code, _):
        expect(code == ModelHubErrorCode.unauthorized && seenCard == nil, "wrong token denied immediately without card")
    case .approved:
        expect(false, "wrong token must be denied")
    }

    // Wrong certificate hash with valid token -> denied (pinned cert check!).
    let spoofedPeer = ModelHubPeer(pid: getpid(), uid: geteuid(), bundleID: peer.bundleID,
                                   signingCertSHA256: String(repeating: "cd", count: 32))
    switch store.authenticate(peer: spoofedPeer, appName: "Viewer", token: issuedToken, cancel: RunCancellation()) {
    case .denied(let code, _):
        expect(code == ModelHubErrorCode.unauthorized, "mismatched signing certificate must be rejected")
    case .approved:
        expect(false, "mismatched signing certificate must not be approved")
    }

    // 3. TokenStatsModel.kindName resolves "external:<clientId>" using the client's displayName.
    ModelHubApp.shared.store.reload()
    let formatted = TokenStatsModel.kindName("external:" + clientID)
    expect(formatted.contains("Viewer"), "TokenStats labels external:<clientId> with displayName: \(formatted)")
    let fallback = TokenStatsModel.kindName("external:deadbeef12345678")
    expect(fallback.contains("deadbeef"), "TokenStats falls back to id prefix for unknown external client: \(fallback)")

    // 4. PhonePermissions formatting avoids leaking JSON/hashes and marks additions as widening.
    expect(PhonePermissions.shown(ModelHubClientsStore.settingsKey, savedRaw).contains("1"),
           "PhonePermissions.shown formats active client count without leaking JSON")
    expect(!PhonePermissions.shown(ModelHubClientsStore.settingsKey, savedRaw).contains(ModelHubCrypto.sha256Hex(issuedToken)),
           "PhonePermissions.shown never leaks token hash")
    expect(PhonePermissions.wider(ModelHubClientsStore.settingsKey, nil, savedRaw),
           "adding an external client counts as widening")

    // 5. Tampering with UserDefaults directly fails closed!
    UserDefaults.app.set(savedRaw + " ", forKey: ModelHubClientsStore.settingsKey)
    expect(store.isRevoked(clientID: clientID), "tampered seal makes isRevoked fail closed")
    // A broken list reads empty, but the app gets a new card, with its old token too (one broken seal once blocked
    // every app for good): only the newly approved app is kept, the old token stays refused, the seal reads whole.
    seenCard = nil
    switch store.authenticate(peer: peer, appName: "Viewer", token: issuedToken, cancel: RunCancellation()) {
    case .approved(let client, let token):
        expect(seenCard != nil && token != nil && token != issuedToken && client.id != clientID,
               "tampered seal never passes the old token; a new card approves the app again")
        expect(!SealedSettings.read(ModelHubClientsStore.settingsKey).broken && store.clients.map(\.id) == [client.id],
               "approving after a broken seal keeps only that app and reseals the list")
        seenCard = nil
        if case .approved = store.authenticate(peer: peer, appName: "Viewer", token: issuedToken, cancel: RunCancellation()) {
            expect(false, "a token from the broken list stays refused")
        }
        expect(seenCard == nil, "the old token on a whole list is refused without a card")
    case .denied(let code, let msg):
        expect(false, "broken list must still allow a new approval card: \(code) \(msg)")
    }
    // No Keychain: no card, and never a token for a list that could not be sealed.
    UserDefaults.app.set("[]", forKey: ModelHubClientsStore.settingsKey)
    SealedSettings.refuseForTests = true
    seenCard = nil
    if case .approved = store.authenticate(peer: peer, appName: "Viewer", token: nil, cancel: RunCancellation()) {
        expect(false, "no Keychain: no approval")
    }
    expect(seenCard == nil, "no Keychain: no card that could not be kept")
    SealedSettings.refuseForTests = false
    SealedSettings.resetForTests()

    // The hang of 2026-12-27: a socket thread approved (writing the sealed list) while the main thread read a switch,
    // with an observer of UserDefaults on the main queue. The write and the reads both finish now.
    SealedSettings.set(nil, forKey: ModelHubClientsStore.settingsKey)
    store.reload()
    let mainWatch = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
        _ = SealedSettings.read("autoApprovalUntil")
    }
    let hangPeer = ModelHubPeer(pid: getpid(), uid: geteuid(), bundleID: "local.test.hang", signingCertSHA256: String(repeating: "12", count: 32))
    var hangResult: ModelHubAuthResult?
    let hangDone = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        hangResult = store.authenticate(peer: hangPeer, appName: "Hang", token: nil, cancel: RunCancellation())
        hangDone.signal()
    }
    let hangEnd = Date().addingTimeInterval(5)
    while hangDone.wait(timeout: .now()) == .timedOut && Date() < hangEnd {
        _ = AutoApproval.untilSeconds   // what the menu bar panel reads (AppDelegate.updatePanel)
        RunLoop.main.run(until: Date().addingTimeInterval(0.001))
    }
    NotificationCenter.default.removeObserver(mainWatch)
    if case .approved? = hangResult {} else { expect(false, "approval from a socket thread while the main thread reads switches finishes (no hang)") }

    // The bundled Eye, signed with this app's own certificate: no card on a first install, a token AI Illuminati no
    // longer knows replaced at once, a revoke kept until the row is removed. Any other signature still gets the card.
    SealedSettings.set(nil, forKey: ModelHubClientsStore.settingsKey)
    store.reload()
    store.ownCertSHA256 = nil
    expect(!store.isCompanion(ModelHubPeer(pid: getpid(), uid: geteuid(), bundleID: ModelHubClientsStore.companionBundleID,
                                           signingCertSHA256: "")), "an unsigned build has no companion")
    let mine = String(repeating: "5e", count: 32)
    store.ownCertSHA256 = mine
    let eye = ModelHubPeer(pid: getpid(), uid: geteuid(), bundleID: ModelHubClientsStore.companionBundleID, signingCertSHA256: mine)
    func eyeHello(_ peer: ModelHubPeer, _ token: String?) -> ModelHubAuthResult {
        store.authenticate(peer: peer, appName: "Eye of Providence", token: token, cancel: RunCancellation())
    }
    seenCard = nil
    var eyeToken = "", eyeID = ""
    if case .approved(let c, let t) = eyeHello(eye, nil) { eyeToken = t ?? ""; eyeID = c.id }
    expect(seenCard == nil && eyeToken.count == 64, "the bundled Eye registers without a card and gets a token")
    if case .approved(let c, let t) = eyeHello(eye, eyeToken) {
        expect(c.id == eyeID && t == nil, "the Eye's token reconnects it")
    } else { expect(false, "the Eye's token reconnects it") }
    if case .approved(let c, let t) = eyeHello(eye, String(repeating: "00", count: 32)) {
        expect(t != nil && t != eyeToken && c.id != eyeID && seenCard == nil, "a stale Eye token is replaced without a card")
        expect(store.clients.filter { $0.bundleID == eye.bundleID }.count == 1, "the Eye keeps one row")
        eyeID = c.id
    } else { expect(false, "a stale Eye token is replaced") }
    // A broken seal: the Eye registers again by itself.
    UserDefaults.app.set((UserDefaults.app.string(forKey: ModelHubClientsStore.settingsKey) ?? "") + " ", forKey: ModelHubClientsStore.settingsKey)
    if case .approved(let c, let t) = eyeHello(eye, eyeToken) {
        expect(t != nil && seenCard == nil && !SealedSettings.read(ModelHubClientsStore.settingsKey).broken, "a broken seal re-registers the Eye")
        eyeID = c.id
    } else { expect(false, "a broken seal re-registers the Eye") }
    store.revoke(eyeID)
    if case .denied(let code, _) = eyeHello(eye, nil) {
        expect(code == ModelHubErrorCode.denied && seenCard == nil, "a revoked Eye stays out, without a card")
    } else { expect(false, "a revoked Eye stays out") }
    store.remove(eyeID)
    if case .approved = eyeHello(eye, nil) {} else { expect(false, "removing the revoked row lets the Eye in again") }
    expect(seenCard == nil, "the Eye never shows a card")
    let otherCert = ModelHubPeer(pid: getpid(), uid: geteuid(), bundleID: ModelHubClientsStore.companionBundleID,
                                 signingCertSHA256: String(repeating: "6f", count: 32))
    _ = eyeHello(otherCert, nil)
    expect(seenCard != nil, "an Eye bundle ID with another certificate gets the card")
    seenCard = nil
    if case .denied(let code, _) = eyeHello(otherCert, String(repeating: "00", count: 32)) {
        expect(code == ModelHubErrorCode.unauthorized && seenCard == nil, "another certificate's wrong token is refused as before")
    } else { expect(false, "another certificate's wrong token is refused") }
    // An unanswered card is asked again later; only a pressed deny says denied.
    let timedPeer = ModelHubPeer(pid: getpid(), uid: geteuid(), bundleID: "local.test.timed", signingCertSHA256: String(repeating: "7a", count: 32))
    store.askApproval = { _, _, _ in .timedOut }
    if case .denied(let code, _) = eyeHello(timedPeer, nil) { expect(code == ModelHubErrorCode.timeout, "an unanswered card says timeout") }
    else { expect(false, "an unanswered card does not approve") }
    store.askApproval = { _, _, _ in .refused }
    if case .denied(let code, _) = eyeHello(timedPeer, nil) { expect(code == ModelHubErrorCode.denied, "a refused card says denied") }
    else { expect(false, "a refused card does not approve") }
    store.ownCertSHA256 = nil

    // Restore cleanly through SealedSettings, then test:
    // 6. Real ProjectCenter.shared approval card path (askApproval == nil!) under AutoApproval scope .all wait 0!
    SealedSettings.set(nil, forKey: ModelHubClientsStore.settingsKey)
    store.reload()
    store.askApproval = nil
    let realCardPeer = ModelHubPeer(pid: getpid(), uid: geteuid(), bundleID: "local.test.realcard",
                                    signingCertSHA256: String(repeating: "ef", count: 32))
    let cardDone = DispatchSemaphore(value: 0)
    var realCardResult: ModelHubAuthResult?
    DispatchQueue.global().async {
        realCardResult = store.authenticate(peer: realCardPeer, appName: "RealCard App", token: nil, cancel: RunCancellation())
        cardDone.signal()
    }
    let waitCardEnd = Date().addingTimeInterval(5)
    var foundCard: ProjectApproval?
    while Date() < waitCardEnd {
        if let req = ProjectCenter.shared.requests.first(where: { $0.title.contains("RealCard App") }) {
            foundCard = req
            expect(req.neverAuto && !req.autoApprove && AutoApproval.at(req) == nil,
                   "real ProjectCenter card has neverAuto=true even under AutoApproval scope .all wait 0")
            ProjectCenter.shared.decide(req.id, allow: true)
            break
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    expect(foundCard != nil && pumped { cardDone.wait(timeout: .now() + 5) } == .success, "real ProjectCenter approval card appeared and completed")
    var realCardClientID = ""
    if case .approved(let c, let tok)? = realCardResult {
        expect(tok != nil && tok!.count == 64, "real ProjectCenter approval issued 256-bit token")
        realCardClientID = c.id
    } else { expect(false, "real ProjectCenter approval should succeed: \(String(describing: realCardResult))") }

    // 7. Concurrent approve + revoke serialization: revoking Client A while approving Client B never resurrects A!
    let group = DispatchGroup()
    store.askApproval = { _, _, _ in .allowed }
    for i in 0..<8 {
        let p = ModelHubPeer(pid: getpid(), uid: geteuid(), bundleID: "local.test.race.\(i)",
                             signingCertSHA256: String(format: "%064x", i + 1))
        group.enter()
        DispatchQueue.global().async {
            _ = store.authenticate(peer: p, appName: "Race \(i)", token: nil, cancel: RunCancellation())
            group.leave()
        }
        if i == 2 {
            group.enter()
            DispatchQueue.global().async {
                store.revoke(realCardClientID)
                group.leave()
            }
        }
    }
    expect(pumped { group.wait(timeout: .now() + 10) } == .success, "concurrent approve+revoke batch finished")
    expect(store.isRevoked(clientID: realCardClientID), "revoked client stays revoked after concurrent approvals")

    // 8. Live socket start/revoke/stop + real localhost HTTP mlx_eye pretend server + mid-flight HTTP cancel!
    SealedSettings.set(nil, forKey: ModelHubClientsStore.settingsKey)
    store.reload()
    struct FixedPeer: ModelHubPeerVerifier {
        let peer: ModelHubPeer
        func verify(fd: Int32) -> Result<ModelHubPeer, ModelHubWireError> { .success(peer) }
    }
    // A separately signed client uses the same transport, with its own grant, display name and token.
    let replacement = ModelHubPeer(pid: getpid(), uid: geteuid(), bundleID: "org.example.skyfall",
                                   signingCertSHA256: String(repeating: "ef", count: 32))
    let sockDir = "/tmp/mh-app-\(UUID().uuidString.prefix(8))"
    let sock = sockDir + "/s.sock"
    let app = ModelHubApp.shared
    app.store.askApproval = { req, _, _ in
        expect(req.neverAuto, "live server approval card has neverAuto")
        return .allowed
    }
    defer {
        app.store.askApproval = nil
        app.stop()
        try? FileManager.default.removeItem(atPath: sockDir)
    }
    app.start(socketPath: sock, peerVerifier: FixedPeer(peer: replacement))
    expect(app.isRunning, "ModelHubApp server started")

    // Connect over UDS, perform hello, verify status works, then test real HTTP mlx_eye session + cancel!
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    expect(fd >= 0, "client socket created")
    defer { close(fd) }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(sock.utf8)
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in raw.copyBytes(from: bytes); raw[bytes.count] = 0 }
    let connected = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    expect(connected == 0, "connected to ModelHubApp socket")
    var tv = timeval(tv_sec: 5, tv_usec: 0)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

    func sendLine(_ text: String) {
        let data = Data((text + "\n").utf8)
        data.withUnsafeBytes { raw in _ = write(fd, raw.baseAddress!, raw.count) }
    }
    func readLine() -> ModelHubServerMessage? {
        var buf = Data(), b: UInt8 = 0
        while read(fd, &b, 1) == 1 {
            if b == 0x0A { break }
            buf.append(b)
        }
        return buf.isEmpty ? nil : try? JSONDecoder().decode(ModelHubServerMessage.self, from: buf)
    }

    sendLine(#"{"id":"h1","op":"hello","params":{"protocol":1,"appName":"Skyfall"}}"#)
    let helloReply = pumped { readLine() } ?? nil
    expect(helloReply?.type == "ok", "hello approved via app store: \(String(describing: helloReply))")
    let liveClientID = helloReply?.data?.objectValue?["clientId"]?.stringValue ?? ""
    expect(!liveClientID.isEmpty && liveClientID != clientID && app.store.displayName(for: liveClientID) == "Skyfall",
           "a replacement client has its own identity and name")

    sendLine(#"{"id":"s1","op":"status"}"#)
    let statusReply = readLine()
    expect(statusReply?.type == "ok" && statusReply?.data?.objectValue?["online"] != nil, "status succeeded over live socket")

    // Real localhost HTTP pretend mlx_eye server through LocalScreenSession (no fake session!), including mid-flight cancel!
    let httpScript = sockDir + "/fake_eye_http.py"
    try! FileManager.default.createDirectory(atPath: sockDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try! """
    import json, sys, time
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a): pass
        def do_POST(self):
            n = int(self.headers.get("Content-Length", "0"))
            body = json.loads(self.rfile.read(n) or b"{}")
            if self.path == "/eye/decide" and body.get("goal") == "slow-http":
                time.sleep(5)
            out = {
                "/eye/keyframe": {"tokens": 77, "vision_ms": 5, "prefill_ms": 8, "unit_pt": 14.0, "need_keyframe": False, "skipped": False},
                "/eye/decide": {"action": {"do": "click", "mark": 4}, "point": [120, 240], "valid": True, "text": "click 4", "prefill_ms": 3, "decode_ms": 4, "total_ms": 7, "need_keyframe": False},
                "/eye/checkpoint": {"tokens": 77},
                "/eye/score": {"scores": [-0.1, -2.5], "prefill_ms": 1, "total_ms": 2},
                "/eye/reset": {"ok": True}
            }.get(self.path, {"ok": True})
            b = json.dumps(out).encode()
            self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
    """.write(toFile: httpScript, atomically: true, encoding: .utf8)
    let eyePort = 30_000 + Int.random(in: 0..<2000)
    let httpProc = Process()
    httpProc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    httpProc.arguments = ["-I", httpScript, String(eyePort)]
    try! httpProc.run()
    defer { httpProc.terminate(); httpProc.waitUntilExit() }
    let savedEyePort = EyeEngine.port
    EyeEngine.port = eyePort
    defer { EyeEngine.port = savedEyePort }
    for _ in 0..<60 where (try? EyeEngine.checkpoint("probe").get()) == nil { Thread.sleep(forTimeInterval: 0.05) }

    // Inject real LocalScreenSession with start() already satisfied so we exercise real HTTP transport + HTTP cancel!
    struct ReadyRealLocalSession: CancellableScreenModelSession {
        let inner: LocalScreenSession
        var isOn: Bool { true }
        var profile: ScreenProfile { inner.profile }
        func start(cancel: RunCancellation?, progress: ((String) -> Void)?) -> String? { nil }
        func stop() {}
        func keyframe(png: Data, screen: CGSize, budget: Int, priority: ScreenPriority, instructions: String, saveCheckpoint: String?) -> Result<ScreenFeed, ScreenFailure> {
            inner.keyframe(png: png, screen: screen, budget: budget, priority: priority, instructions: instructions, saveCheckpoint: saveCheckpoint)
        }
        func keyframe(png: Data, screen: CGSize, budget: Int, priority: ScreenPriority, instructions: String, saveCheckpoint: String?, cancel: RunCancellation?) -> Result<ScreenFeed, ScreenFailure> {
            inner.keyframe(png: png, screen: screen, budget: budget, priority: priority, instructions: instructions, saveCheckpoint: saveCheckpoint, cancel: cancel)
        }
        func delta(_ crops: [(png: Data, rect: CGRect)], priority: ScreenPriority, budget: Int, allowMulti: Bool, saveCheckpoint: String?) -> Result<ScreenFeed, ScreenFailure> {
            inner.delta(crops, priority: priority, budget: budget, allowMulti: allowMulti, saveCheckpoint: saveCheckpoint)
        }
        func delta(_ crops: [(png: Data, rect: CGRect)], priority: ScreenPriority, budget: Int, allowMulti: Bool, saveCheckpoint: String?, cancel: RunCancellation?) -> Result<ScreenFeed, ScreenFailure> {
            inner.delta(crops, priority: priority, budget: budget, allowMulti: allowMulti, saveCheckpoint: saveCheckpoint, cancel: cancel)
        }
        func decide(goal: String, note: String, maxTokens: Int, fromCheckpoint: String?, restoreAfter: Bool) -> Result<ScreenAnswer, ScreenFailure> {
            inner.decide(goal: goal, note: note, maxTokens: maxTokens, fromCheckpoint: fromCheckpoint, restoreAfter: restoreAfter)
        }
        func decide(goal: String, note: String, maxTokens: Int, fromCheckpoint: String?, restoreAfter: Bool, cancel: RunCancellation?) -> Result<ScreenAnswer, ScreenFailure> {
            inner.decide(goal: goal, note: note, maxTokens: maxTokens, fromCheckpoint: fromCheckpoint, restoreAfter: restoreAfter, cancel: cancel)
        }
        func checkpoint(_ name: String) -> Result<Int, ScreenFailure> { inner.checkpoint(name) }
        func checkpoint(_ name: String, cancel: RunCancellation?) -> Result<Int, ScreenFailure> { inner.checkpoint(name, cancel: cancel) }
        func restore(_ name: String) -> Result<Int, ScreenFailure> { inner.restore(name) }
        func restore(_ name: String, cancel: RunCancellation?) -> Result<Int, ScreenFailure> { inner.restore(name, cancel: cancel) }
        func reset() { inner.reset() }
        func score(_ candidates: [String], question: String, fromCheckpoint: String?) -> Result<ScreenScores, ScreenFailure> {
            inner.score(candidates, question: question, fromCheckpoint: fromCheckpoint)
        }
        func score(_ candidates: [String], question: String, fromCheckpoint: String?, cancel: RunCancellation?) -> Result<ScreenScores, ScreenFailure> {
            inner.score(candidates, question: question, fromCheckpoint: fromCheckpoint, cancel: cancel)
        }
    }
    let httpSrv = ModelHubServer(socketPath: sockDir + "/http.sock", peerVerifier: FixedPeer(peer: replacement), authorizer: app.store)
    httpSrv.screenSessionFactory = { _ in ReadyRealLocalSession(inner: LocalScreenSession(repo: "mlx-community/Qwen3.5-2B-4bit")) }
    try! httpSrv.start()
    defer { httpSrv.stop() }
    let hfd = socket(AF_UNIX, SOCK_STREAM, 0)
    defer { close(hfd) }
    var haddr = sockaddr_un(); haddr.sun_family = sa_family_t(AF_UNIX)
    let hbytes = Array((sockDir + "/http.sock").utf8)
    withUnsafeMutableBytes(of: &haddr.sun_path) { raw in raw.copyBytes(from: hbytes); raw[hbytes.count] = 0 }
    expect(withUnsafePointer(to: &haddr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(hfd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } } == 0, "connected to http test server")
    _ = setsockopt(hfd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    func hSend(_ s: String) { let d = Data((s + "\n").utf8); d.withUnsafeBytes { _ = write(hfd, $0.baseAddress!, $0.count) } }
    func hRead() -> ModelHubServerMessage? {
        var buf = Data(), b: UInt8 = 0
        while read(hfd, &b, 1) == 1 { if b == 0x0A { break }; buf.append(b) }
        return buf.isEmpty ? nil : try? JSONDecoder().decode(ModelHubServerMessage.self, from: buf)
    }
    let liveToken = helloReply?.data?.objectValue?["issuedToken"]?.stringValue ?? ""
    hSend(#"{"id":"hh","op":"hello","params":{"protocol":1,"appName":"Skyfall","token":"\#(liveToken)"}}"#)
    expect(hRead()?.type == "ok", "http server hello ok")
    hSend(#"{"id":"hs","op":"screen.session.start","params":{"sessionId":"live"}}"#)
    expect(hRead()?.type == "ok", "real HTTP LocalScreenSession started")
    let pngB64 = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]).base64EncodedString()
    hSend(#"{"id":"hk","op":"screen.session.keyframe","params":{"sessionId":"live","image":{"base64":"\#(pngB64)"},"screen":{"w":1440,"h":900},"budget":960}}"#)
    expect(hRead()?.data?.objectValue?["tokens"]?.intValue == 77, "real HTTP keyframe round-trip")
    hSend(#"{"id":"hd","op":"screen.session.decide","params":{"sessionId":"live","goal":"click button"}}"#)
    expect(hRead()?.data?.objectValue?["mark"]?.intValue == 4, "real HTTP decide round-trip")
    // Cancel an in-flight slow HTTP /eye/decide immediately!
    let cancelStart = Date()
    hSend(#"{"id":"hd-slow","op":"screen.session.decide","params":{"sessionId":"live","goal":"slow-http"}}"#)
    Thread.sleep(forTimeInterval: 0.15)
    hSend(#"{"id":"hc-slow","op":"cancel","params":{"target":"hd-slow"}}"#)
    var sawCancelOK = false, sawDecideCancelled = false
    for _ in 0..<4 {
        guard let m = hRead() else { break }
        if m.id == "hc-slow" && m.type == "ok" { sawCancelOK = true }
        if m.id == "hd-slow" && m.type == "error" && m.code == ModelHubErrorCode.cancelled { sawDecideCancelled = true }
        if sawCancelOK && sawDecideCancelled { break }
    }
    expect(sawCancelOK && sawDecideCancelled && Date().timeIntervalSince(cancelStart) < 2.5,
           "mid-flight cancel aborts in-flight HTTP screen.session.decide immediately")

    // Revoke client -> server immediately closes the active connection.
    app.store.revoke(liveClientID)
    sendLine(#"{"id":"s2","op":"status"}"#)
    let afterRevoke = readLine()
    expect(afterRevoke == nil || afterRevoke?.type == "error", "revoking disconnects active client immediately")

    app.store.remove(liveClientID)
    app.stop()
    expect(!app.isRunning && !FileManager.default.fileExists(atPath: sock), "ModelHubApp stop cleans up socket")
    print("PASS: ModelHubApp (sealed clients, real ProjectCenter neverAuto card, concurrent revoke/approve, real HTTP mlx_eye + cancel, TokenStats external tag, live revoke disconnect)")
}
