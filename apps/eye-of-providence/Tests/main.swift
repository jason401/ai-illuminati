import AppKit
import SwiftUI
import Darwin

// Independent isolated test suite for Eye of Providence.
// Runs under EYE_TEST_HOME (mktemp -d); never touches real home, real Keychain, real UserDefaults, or AI Illuminati.

func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    if !condition() {
        fputs("FAIL (\(file):\(line)): \(message)\n", stderr)
        exit(1)
    }
}

// MARK: - Fake modelhub.sock NDJSON Server for #6

final class FakeModelHubServer: @unchecked Sendable {
    let socketPath: String
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var running = false
    private var clientFDs: [Int32] = []
    var protocolVersion = 1
    var issuedToken = "test-token-256bit-abcdef0123456789"
    var slowInferSec: Double = 0
    var receivedOps: [String] = []
    var receivedImageBytes: [Int] = []
    var receivedTempFilePaths: [String] = []
    /// Scripted replies (EyeTestHub in eye_hub.swift): answers `op` itself and returns true, or false for the default reply
    /// below. `reply` writes one NDJSON message for this request (its id added); `cancelled` reads the client's `cancel`.
    var script: ((_ op: String, _ params: [String: Any], _ reply: ([String: Any]) -> Void, _ cancelled: () -> Bool) -> Bool)? {
        get { lock.withLock { scriptHandler } }
        set { lock.withLock { scriptHandler = newValue } }
    }
    private var scriptHandler: ((_ op: String, _ params: [String: Any], _ reply: ([String: Any]) -> Void, _ cancelled: () -> Bool) -> Bool)?

    init(socketPath: String) { self.socketPath = socketPath }

    func start() {
        let dir = (socketPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        expect(fd >= 0, "fake server socket()")
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        unlink(socketPath)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in raw.copyBytes(from: bytes); raw[bytes.count] = 0 }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        expect(rc == 0 && listen(fd, 8) == 0, "fake server bind/listen")
        lock.withLock { listenFD = fd; running = true }
        Thread.detachNewThread { [weak self] in self?.acceptLoop(fd) }
    }

    func dropAllClients() {
        let fds = lock.withLock { let x = clientFDs; clientFDs = []; return x }
        for f in fds { _ = shutdown(f, SHUT_RDWR) }
    }

    func stop() {
        let (lfd, fds): (Int32, [Int32]) = lock.withLock {
            running = false
            let l = listenFD; listenFD = -1
            let c = clientFDs; clientFDs = []
            return (l, c)
        }
        if lfd >= 0 { _ = shutdown(lfd, SHUT_RDWR); close(lfd) }
        for f in fds { _ = shutdown(f, SHUT_RDWR) }
        unlink(socketPath)
    }

    private func acceptLoop(_ lfd: Int32) {
        while lock.withLock({ running }) {
            let cfd = accept(lfd, nil, nil)
            if cfd < 0 { break }
            var one: Int32 = 1
            _ = setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            lock.withLock { clientFDs.append(cfd) }
            Thread.detachNewThread { [weak self] in self?.clientLoop(cfd) }
        }
    }

    private func send(_ fd: Int32, _ msg: [String: Any], writeLock: NSLock) {
        guard var data = try? JSONSerialization.data(withJSONObject: msg) else { return }
        data.append(0x0A)
        writeLock.withLock {
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var sent = 0
                while sent < raw.count {
                    let n = write(fd, base.advanced(by: sent), raw.count - sent)
                    if n <= 0 { return }
                    sent += n
                }
            }
        }
    }

    private func clientLoop(_ fd: Int32) {
        let wlock = NSLock()
        let cancelLock = NSLock()
        var cancelledIDs: Set<String> = []
        defer {
            _ = shutdown(fd, SHUT_RDWR)
            wlock.withLock {}
            close(fd)
        }
        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 16384)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { return }
            buf.append(contentsOf: chunk.prefix(n))
            while let nl = buf.firstIndex(of: 0x0A) {
                let line = Data(buf[buf.startIndex..<nl])
                buf.removeSubrange(buf.startIndex...nl)
                guard let req = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let id = req["id"] as? String, let op = req["op"] as? String else { continue }
                let params = req["params"] as? [String: Any] ?? [:]
                lock.withLock { receivedOps.append(op) }

                if op == "cancel" {
                    if let target = params["target"] as? String { cancelLock.withLock { _ = cancelledIDs.insert(target) } }
                    send(fd, ["id": id, "type": "ok", "data": ["cancelled": true]], writeLock: wlock)
                    continue
                }

                DispatchQueue.global().async { [weak self] in
                    guard let self else { return }
                    self.handle(id: id, op: op, params: params, fd: fd, wlock: wlock, isCancelled: {
                        cancelLock.withLock { cancelledIDs.contains(id) }
                    })
                }
            }
        }
    }

    private func handle(id: String, op: String, params: [String: Any], fd: Int32, wlock: NSLock, isCancelled: () -> Bool) {
        if let script, script(op, params, { msg in
            var out = msg
            out["id"] = id
            self.send(fd, out, writeLock: wlock)
        }, isCancelled) { return }
        switch op {
        case "hello":
            let v = params["protocol"] as? Int ?? 0
            if v != protocolVersion {
                send(fd, ["id": id, "type": "error", "code": "protocol_mismatch", "message": "Mismatch"], writeLock: wlock)
                return
            }
            var data: [String: Any] = ["protocol": 1, "serverVersion": "1", "clientId": "eye-client-1", "scopes": ["text", "vision", "screen", "local_screen"]]
            if params["token"] == nil { data["issuedToken"] = issuedToken }
            send(fd, ["id": id, "type": "ok", "data": data], writeLock: wlock)
        case "status":
            send(fd, ["id": id, "type": "ok", "data": [
                "online": true, "screenEngineReady": true, "screenIsOn": false,
                "defaultScreenModel": ["kind": "local", "recordId": "eye:mlx-community/Qwen3.5-2B-4bit"]
            ]], writeLock: wlock)
        case "models.list":
            send(fd, ["id": id, "type": "ok", "data": [
                "accounts": [["id": "acc-p", "provider": "claude", "name": "Personal", "isSchool": false, "isLocal": false]],
                "models": [
                    ["ref": ["kind": "cloud", "accountId": "acc-p", "model": "claude-haiku-4-5", "effort": "low"],
                     "title": "Claude Haiku", "shortTitle": "Haiku 4.5", "kind": "cloud", "company": "claude",
                     "tier": "small", "abilities": ["vision", "ephemeral", "streams"], "personal": true, "pair": false],
                    ["ref": ["kind": "local", "recordId": "eye:mlx-community/Qwen3.5-2B-4bit"],
                     "title": "Qwen3.5 2B", "shortTitle": "Qwen3.5 2B", "kind": "local", "company": "local",
                     "tier": "small", "abilities": ["vision", "ephemeral"], "personal": true, "pair": false]
                ],
                "excluded": [["accountId": "acc-s", "name": "Stanford", "why": "School account excluded"]]
            ]], writeLock: wlock)
        case "models.refresh":
            send(fd, ["id": id, "type": "ok", "data": ["refreshed": 1]], writeLock: wlock)
        case "models.pick":
            send(fd, ["id": id, "type": "ok", "data": [
                "status": "picked",
                "picked": ["ref": ["kind": "cloud", "accountId": "acc-p", "model": "claude-haiku-4-5", "effort": "low"],
                           "title": "Claude Haiku", "shortTitle": "Haiku 4.5", "kind": "cloud", "company": "claude",
                           "tier": "small", "abilities": ["vision", "ephemeral"], "personal": true, "pair": false]
            ]], writeLock: wlock)
        case "infer.warm":
            send(fd, ["id": id, "type": "ok", "data": ["callerId": params["callerId"] ?? ""]], writeLock: wlock)
        case "infer.dropCaller":
            send(fd, ["id": id, "type": "ok", "data": ["dropped": true]], writeLock: wlock)
        case "infer.run":
            if let imgs = params["images"] as? [[String: Any]] {
                for img in imgs {
                    if let path = img["path"] as? String {
                        let data = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
                        lock.withLock { receivedImageBytes.append(data.count); receivedTempFilePaths.append(path) }
                    } else if let b64 = img["base64"] as? String, let data = Data(base64Encoded: b64) {
                        lock.withLock { receivedImageBytes.append(data.count) }
                    }
                }
            }
            send(fd, ["id": id, "type": "event", "name": "launch"], writeLock: wlock)
            send(fd, ["id": id, "type": "chunk", "text": "{\"action\": \"done\", \"text\": \"ok\"}\n"], writeLock: wlock)
            send(fd, ["id": id, "type": "event", "name": "first"], writeLock: wlock)
            let wait = lock.withLock { slowInferSec }
            if wait > 0 {
                let end = Date().addingTimeInterval(wait)
                while Date() < end {
                    if isCancelled() {
                        send(fd, ["id": id, "type": "error", "code": "cancelled", "message": "Cancelled"], writeLock: wlock)
                        return
                    }
                    Thread.sleep(forTimeInterval: 0.02)
                }
            }
            send(fd, ["id": id, "type": "ok", "data": ["text": "{\"action\": \"done\", \"text\": \"ok\"}"]], writeLock: wlock)
        case "screen.session.start":
            send(fd, ["id": id, "type": "progress", "text": "loading"], writeLock: wlock)
            send(fd, ["id": id, "type": "ok", "data": [
                "sessionId": params["sessionId"] ?? "",
                "profile": ["budget": 960, "contextCrop": true, "rekeyShare": 0.35, "measured": true]
            ]], writeLock: wlock)
        case "screen.session.stop":
            send(fd, ["id": id, "type": "ok", "data": ["stopped": true]], writeLock: wlock)
        case "screen.session.keyframe":
            send(fd, ["id": id, "type": "ok", "data": ["tokens": 88, "visionMS": 6, "prefillMS": 9, "unitPoints": 14.0, "needKeyframe": false, "skipped": false]], writeLock: wlock)
        case "screen.session.delta":
            send(fd, ["id": id, "type": "ok", "data": ["tokens": 94, "visionMS": 2, "prefillMS": 3, "needKeyframe": false, "skipped": false]], writeLock: wlock)
        case "screen.session.decide":
            send(fd, ["id": id, "type": "ok", "data": [
                "action": "click", "mark": 2, "x": 500.0, "y": 400.0,
                "point": ["x": 720.0, "y": 360.0], "valid": true, "raw": "click #2",
                "prefillMS": 4, "decodeMS": 6, "totalMS": 10, "needKeyframe": false
            ]], writeLock: wlock)
        case "screen.session.checkpoint", "screen.session.restore":
            send(fd, ["id": id, "type": "ok", "data": ["tokens": 88]], writeLock: wlock)
        case "screen.session.reset":
            send(fd, ["id": id, "type": "ok", "data": [:]], writeLock: wlock)
        case "screen.session.score":
            send(fd, ["id": id, "type": "ok", "data": [
                "scores": [["candidate": "yes", "logProb": -0.05], ["candidate": "no", "logProb": -3.2]],
                "shares": [0.959, 0.041], "prefillMS": 1, "totalMS": 3
            ]], writeLock: wlock)
        default:
            send(fd, ["id": id, "type": "error", "code": "not_found", "message": "Unknown"], writeLock: wlock)
        }
    }
}

// MARK: - Test 1: Isolation & Migration (#5, #8)

func testIsolationAndMigration() {
    let envHome = ProcessInfo.processInfo.environment["EYE_TEST_HOME"] ?? ""
    expect(!envHome.isEmpty && !EyeStore.usesRealHome && EyeStore.home == envHome, "tests must stay strictly isolated under EYE_TEST_HOME")
    EyeStore.resetTestDefaults()

    let legacySuite = "eye.test.legacy.\(UUID().uuidString.prefix(8))"
    let legacy = UserDefaults(suiteName: legacySuite)!
    defer { legacy.removePersistentDomain(forName: legacySuite) }
    legacy.set("fast", forKey: "eyeSpeed")
    legacy.set("ko-KR", forKey: "eyeVoiceLanguage")
    legacy.set("Use Chrome", forKey: "eyeInstructions")
    // Sensitive keys MUST NOT be migrated!
    legacy.set(true, forKey: "eyeHandsFull")
    legacy.set("full", forKey: "eyeHandsMode")
    legacy.set(["acc-1": "any"], forKey: "eyeCloudConsent")

    EyeMigration.migrateOnceIfNeeded(from: legacy)
    expect(UserDefaults.app.string(forKey: "eyeSpeed") == "fast", "non-sensitive eyeSpeed migrated")
    expect(UserDefaults.app.string(forKey: "eyeVoiceLanguage") == "ko-KR", "non-sensitive voiceLanguage migrated")
    expect(UserDefaults.app.string(forKey: "eyeInstructions") == "Use Chrome", "non-sensitive instructions migrated")
    expect(UserDefaults.app.object(forKey: "eyeHandsFull") == nil, "sensitive eyeHandsFull MUST NOT be migrated")
    expect(UserDefaults.app.object(forKey: "eyeHandsMode") == nil, "sensitive eyeHandsMode MUST NOT be migrated")
    expect(UserDefaults.app.object(forKey: "eyeCloudConsent") == nil, "sensitive eyeCloudConsent MUST NOT be migrated")
    expect(!EyeHands.fullAccess, "migrated Eye starts safely with fullAccess == false")

    // Second migration call is a no-op
    legacy.set("deliberate", forKey: "eyeSpeed")
    EyeMigration.migrateOnceIfNeeded(from: legacy)
    expect(UserDefaults.app.string(forKey: "eyeSpeed") == "fast", "migration runs only once")
    print("PASS: Isolation & one-time non-sensitive migration")
}

// MARK: - Test 2: ModelHubClient & RemoteScreenBrain (#6)

func testModelHubClientAndRemoteBrain() {
    let sockDir = "/tmp/eye-cli-test-\(UUID().uuidString.prefix(8))"
    let sock = sockDir + "/modelhub.sock"
    defer { try? FileManager.default.removeItem(atPath: sockDir) }

    let fake = FakeModelHubServer(socketPath: sock)
    fake.start()
    defer { fake.stop() }

    let tokenStore = ModelHubTokenStore(useRealKeychain: false)
    let client = ModelHubClient(socketPath: { sock }, appName: "Eye of Providence", tokenStore: tokenStore)

    // Handshake issues and saves token
    let res1 = client.connectNow(timeout: 5)
    if case .success(.connected(let cid, _)) = res1 {
        expect(cid == "eye-client-1", "connected with clientId")
    } else { expect(false, "connectNow failed: \(res1)") }
    expect(tokenStore.load() == fake.issuedToken, "issued token stored in tokenStore")

    // Status, models.list, models.refresh, models.pick
    if case .success(let st) = client.fetchStatus() {
        expect(st.online && st.screenEngineReady && st.defaultScreenModel == .local(recordID: "eye:mlx-community/Qwen3.5-2B-4bit"), "status decoded")
    } else { expect(false, "fetchStatus failed") }

    if case .success(let snap) = client.fetchModels() {
        expect(snap.accounts.count == 1 && snap.models.count == 2 && snap.excluded.count == 1, "models.list decoded")
    } else { expect(false, "fetchModels failed") }

    if case .success(let n) = client.refreshModels() { expect(n == 1, "models.refresh ok") } else { expect(false, "models.refresh failed") }

    if case .success(.picked(let info, _)) = client.pickModel(choice: .auto(.small)) {
        expect(info.shortTitle == "Haiku 4.5", "models.pick ok")
    } else { expect(false, "models.pick failed") }

    // infer.warm + infer.run with >256KB image (0600 file handoff + immediate delete!) + streaming chunks
    let ref = ModelRef.cloud(accountID: "acc-p", model: "claude-haiku-4-5", effort: "low")
    expect((try? client.inferWarm(callerId: "slot-a", ref: ref).get()) != nil, "infer.warm ok")
    let bigPNG = Data(repeating: 0x55, count: 300 * 1024)
    var events: [String] = [], chunks: [String] = []
    let runRes = client.inferRun(ref: ref, callerId: "slot-a", prompt: "do something", images: [bigPNG],
                                 onEvent: { events.append($0) }, onChunk: { chunks.append($0) })
    if case .success(let text) = runRes {
        expect(text.contains("done") && events.contains("first") && !chunks.isEmpty, "infer.run streamed events & chunks")
    } else { expect(false, "infer.run failed: \(runRes)") }
    expect(fake.receivedImageBytes.first == bigPNG.count, "server received full 300KB file image")
    if let tempPath = fake.receivedTempFilePaths.first {
        expect(!FileManager.default.fileExists(atPath: tempPath), "client deleted 0600 temp image file immediately after infer.run")
    } else { expect(false, "300KB image should have used file path handoff") }
    expect((try? client.inferDropCaller(callerId: "slot-a").get()) == true, "infer.dropCaller ok")

    // Mid-flight cancel interrupts slow infer.run immediately!
    fake.slowInferSec = 5.0
    let cancel = RunCancellation()
    let startedAt = Date()
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { cancel.cancel() }
    let cancelledRes = client.inferRun(ref: ref, prompt: "slow", images: [Data([1, 2, 3])], cancel: cancel)
    if case .failure(let err) = cancelledRes {
        expect(err.code == ModelHubErrorCode.cancelled && Date().timeIntervalSince(startedAt) < 2.5, "cancel aborted slow infer.run promptly: \(err)")
    } else { expect(false, "slow infer.run should have been cancelled") }
    fake.slowInferSec = 0

    // RemoteScreenBrain full round-trip over screen.session.*
    let brainSem = DispatchSemaphore(value: 0)
    var startErr: String? = "unset", gotProgress = false
    var brainRef: RemoteScreenBrain?
    DispatchQueue.main.async {
        let brain = RemoteScreenBrain(client: client)
        brainRef = brain
        brain.start(progress: { if $0 == "loading" { gotProgress = true } }) { why in
            startErr = why
            brainSem.signal()
        }
    }
    let deadline = Date().addingTimeInterval(5)
    while brainSem.wait(timeout: .now()) == .timedOut && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    expect(startErr == nil && gotProgress, "RemoteScreenBrain.start streamed progress and succeeded")
    let brain = brainRef!
    expect(brain.isOn && brain.profile.budget == 960, "RemoteScreenBrain profile received")
    if case .success(let f) = brain.keyframe(png: Data([1, 2, 3]), screen: CGSize(width: 1440, height: 900), budget: 960, priority: .speechStart, instructions: "", saveCheckpoint: "clean") {
        expect(f.tokens == 88, "RemoteScreenBrain.keyframe ok")
    } else { expect(false, "keyframe failed") }
    if case .success(let f) = brain.delta([(png: Data([1, 2, 3]), rect: CGRect(x: 0, y: 0, width: 50, height: 50))], priority: .preAction, budget: 384, allowMulti: false, saveCheckpoint: nil) {
        expect(f.tokens == 94, "RemoteScreenBrain.delta ok")
    } else { expect(false, "delta failed") }
    if case .success(let ans) = brain.decide(goal: "click", note: "", maxTokens: 64, fromCheckpoint: "clean", restoreAfter: true) {
        expect(ans.action == "click" && ans.mark == 2 && ans.point == CGPoint(x: 720, y: 360), "RemoteScreenBrain.decide ok")
    } else { expect(false, "decide failed") }
    expect((try? brain.checkpoint("c1").get()) == 88 && (try? brain.restore("c1").get()) == 88, "checkpoint/restore ok")
    if case .success(let sc) = brain.score(["yes", "no"], question: "done?") {
        expect(sc.best?.candidate == "yes" && (sc.best?.share ?? 0) > 0.9, "RemoteScreenBrain.score ok")
    } else { expect(false, "score failed") }
    brain.reset()
    MainActor.assumeIsolated { brain.stop() }
    Thread.sleep(forTimeInterval: 0.1)

    // Unexpected server drop fires onDisconnect cleanly!
    var disconnectedMsg: String?
    client.onDisconnect = { disconnectedMsg = $0 }
    fake.dropAllClients()
    let dropWait = Date().addingTimeInterval(3)
    while disconnectedMsg == nil && Date() < dropWait { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    expect(disconnectedMsg != nil && !client.isConnected, "server drop triggers onDisconnect cleanly")

    // Reconnect with persisted token succeeds without re-issuing token!
    let res2 = client.connectNow(timeout: 5)
    expect(client.isConnected, "reconnect with saved token succeeded: \(res2)")
    client.disconnect()

    // The real app's check: this unsigned test process is not AI Illuminati, so nothing (no hello, no token) goes out.
    let opsBefore = fake.receivedOps.count
    let guarded = ModelHubClient(socketPath: { sock }, appName: "Eye of Providence", tokenStore: tokenStore,
                                 serverCheck: SignedIlluminatiServer())
    if case .failure(let e) = guarded.connectNow(timeout: 5) {
        Thread.sleep(forTimeInterval: 0.2)
        expect(e.code == ModelHubErrorCode.unauthorized && fake.receivedOps.count == opsBefore && !guarded.isConnected,
               "a listener that is not AI Illuminati signed like this app gets no hello and no token: \(e.message)")
    } else { expect(false, "an unsigned listener must be refused before hello") }
    expect(SignedIlluminatiServer().refusal(fd: -1) != nil, "no peer at all is refused")

    // Protocol mismatch sets .protocolMismatch
    fake.protocolVersion = 2
    let mismatch = client.connectNow(timeout: 5)
    if case .failure(let e) = mismatch {
        expect(e.code == ModelHubErrorCode.protocolMismatch, "protocol mismatch reported cleanly")
    } else { expect(false, "protocol mismatch should fail") }
    fake.protocolVersion = 1

    // A refused card: the auto-connect loop does not ask again every few seconds; Reconnect asks once more.
    var hellos = 0
    fake.script = { op, _, reply, _ in
        guard op == "hello" else { return false }
        hellos += 1
        reply(["type": "error", "code": ModelHubErrorCode.denied, "message": "denied"])
        return true
    }
    let refused = ModelHubClient(socketPath: { sock }, appName: "Eye of Providence",
                                 tokenStore: ModelHubTokenStore(useRealKeychain: false), serverCheck: AnyModelHubServer())
    refused.startAutoConnect()
    Thread.sleep(forTimeInterval: 3.5)
    let afterDenial = hellos
    refused.triggerReconnect()
    Thread.sleep(forTimeInterval: 0.5)
    refused.stopAutoConnect()
    fake.script = nil
    expect(afterDenial == 1 && hellos == 2, "a denied hello waits for Reconnect instead of a new card every few seconds (\(afterDenial), \(hellos))")
    expect(refused.stateNow.label.contains(L("다시 연결", "Reconnect")), "a denial says how to ask again: \(refused.stateNow.label)")

    // An unanswered card: asked again later (30 s), not every few seconds.
    hellos = 0
    fake.script = { op, _, reply, _ in
        guard op == "hello" else { return false }
        hellos += 1
        reply(["type": "error", "code": ModelHubErrorCode.timeout, "message": "card not answered"])
        return true
    }
    let unanswered = ModelHubClient(socketPath: { sock }, appName: "Eye of Providence",
                                    tokenStore: ModelHubTokenStore(useRealKeychain: false), serverCheck: AnyModelHubServer())
    unanswered.startAutoConnect()
    Thread.sleep(forTimeInterval: 3.5)
    unanswered.stopAutoConnect()
    fake.script = nil
    expect(hellos == 1, "an unanswered card is not asked again every few seconds (\(hellos))")

    // A token AI Illuminati no longer knows: dropped, and the same connect registers again without one.
    var staleHellos: [String?] = []
    fake.script = { op, params, reply, _ in
        guard op == "hello" else { return false }
        staleHellos.append(params["token"] as? String)
        guard params["token"] as? String == "stale-token" else { return false }
        reply(["type": "error", "code": ModelHubErrorCode.unauthorized, "message": "Client token is invalid or revoked."])
        return true
    }
    let staleTokens = ModelHubTokenStore(useRealKeychain: false)
    staleTokens.save("stale-token")
    let stale = ModelHubClient(socketPath: { sock }, appName: "Eye of Providence", tokenStore: staleTokens, serverCheck: AnyModelHubServer())
    let staleRes = stale.connectNow(timeout: 5)
    fake.script = nil
    expect(stale.isConnected && staleTokens.load() == fake.issuedToken && staleHellos == ["stale-token", nil],
           "a stale token is dropped and a new one taken in the same connect: \(staleRes) \(staleHellos)")
    stale.disconnect()
    print("PASS: ModelHubClient & RemoteScreenBrain (handshake, token persist, 0600 file handoff, stream, cancel, screen.session.*, disconnect recovery, protocol mismatch, no re-ask after denial or an unanswered card, stale token replaced)")
}

// Exercise the app's background loop without calling connectNow or nudging it to retry.
func testModelHubAutoConnect() {
    let path = EyeStore.home + "/late-hub.sock"
    let tokens = ModelHubTokenStore(useRealKeychain: false)
    let client = ModelHubClient(socketPath: { path }, tokenStore: tokens)
    var connections = 0
    client.onConnected = { connections += 1 }
    client.startAutoConnect()
    defer { client.stopAutoConnect(); client.disconnect() }

    let offline = ModelHubClient.ConnectionState.disconnected(L("AI Illuminati가 꺼져 있어요", "AI Illuminati is not running"))
    eyeSpin(5) { client.connectionState == offline }
    expect(client.connectionState == offline, "starting without a socket publishes the offline notice")

    let first = FakeModelHubServer(socketPath: path)
    first.start()
    eyeSpin(10) { connections == 1 && client.hubStatus.online && !client.snapshot.models.isEmpty }
    expect(connections == 1 && client.isConnected && client.hubStatus.online && !client.snapshot.models.isEmpty,
           "a late server connects and refreshes status and models automatically")
    let issued = first.issuedToken
    expect(tokens.load() == issued, "first connection stored the token")
    first.stop()
    eyeSpin(5) { !client.connectionState.isConnected }
    expect(!client.isConnected && !client.connectionState.isConnected, "server exit publishes the drop")

    let second = FakeModelHubServer(socketPath: path)
    let lock = NSLock()
    var tokenRejected = false
    second.script = { op, params, reply, _ in
        guard op == "hello", params["token"] as? String != issued else { return false }
        lock.withLock { tokenRejected = true }
        reply(["type": "error", "code": ModelHubErrorCode.denied, "message": "expected saved token"])
        return true
    }
    second.start()
    defer { second.stop() }
    eyeSpin(10) { connections == 2 || lock.withLock { tokenRejected } }
    expect(!lock.withLock { tokenRejected }, "restart hello had a missing or wrong token (\(client.connectionState))")
    expect(connections == 2 && client.connectionState.isConnected && (try? client.fetchStatus().get())?.online == true,
           "automatic reconnect failed after restart (connections=\(connections), state=\(client.connectionState))")
    print("PASS: ModelHub automatic connection after offline start and server restart")
}

// MARK: - Test 3: ScreenAndHands Security Hardening & EyeSealedSettings (#7)

func testScreenAndHandsSecurity() {
    EyeSealedSettings.resetForTests()
    EyeStore.resetTestDefaults()

    // System Settings MUST require a card EVEN IN FULL ACCESS!
    for bundle in ["com.apple.systempreferences", "com.apple.Settings", "com.apple.keychainaccess", "com.1password.1password"] {
        expect(MacControl.verdict(rule: .on, bundle: bundle, own: false, secure: false, allowed: [], refused: [], reaskSensitive: true, full: true) == .ask,
               "\(bundle) MUST ask with a card even under Full Access!")
    }
    // Normal apps allowed under full access
    expect(MacControl.verdict(rule: .on, bundle: "com.apple.Safari", own: false, secure: false, allowed: [], refused: [], reaskSensitive: true, full: true) == .allow,
           "Safari allowed under Full Access")

    // BOTH Eye of Providence AND AI Illuminati windows MUST be blocked!
    for ownBundle in [EyeStore.bundleID, EyeStore.illuminatiBundleID] {
        expect(MacControl.isProtectedOwnBundle(ownBundle), "\(ownBundle) recognized as protected own bundle")
        expect(!EyeHands.allowedApp(ownBundle), "EyeHands.allowedApp blocks \(ownBundle)")
        if case .block = MacControl.verdict(rule: .on, bundle: ownBundle, own: false, secure: false, allowed: [ownBundle], refused: [], reaskSensitive: false, full: true) {
            // ok
        } else {
            expect(false, "MacControl.verdict MUST block \(ownBundle) even under Full Access and allowed set!")
        }
    }

    // EyeSealedSettings tamper detection & fail-closed
    EyeHands.setFullAccess(true)
    expect(EyeHands.fullAccess, "sealed fullAccess reads true when written through app")
    // External `defaults write` tampering breaks the seal -> fail closed to false!
    UserDefaults.app.set(true, forKey: "eyeHandsFull")
    var seals = UserDefaults.app.dictionary(forKey: EyeSealedSettings.sealKey) as? [String: String] ?? [:]
    seals["eyeHandsFull"] = "forged"
    UserDefaults.app.set(seals, forKey: EyeSealedSettings.sealKey)
    expect(!EyeHands.fullAccess, "tampered seal fails closed to fullAccess == false")
    // Refused Keychain also fails closed!
    EyeSealedSettings.resetForTests()
    EyeSealedSettings.refuseForTests = true
    expect(EyeSealedSettings.read("eyeHandsFull").broken && !EyeHands.fullAccess, "unreadable Keychain fails closed")
    EyeSealedSettings.resetForTests()
    // A switch already in the settings when the seal's secret is new was written by someone else: removed, not sealed.
    EyeStore.resetTestDefaults()
    UserDefaults.app.set(true, forKey: "eyeHandsFull")
    UserDefaults.app.set("full", forKey: "eyeHandsMode")
    expect(!EyeHands.fullAccess && UserDefaults.app.object(forKey: "eyeHandsFull") == nil
           && UserDefaults.app.object(forKey: "eyeHandsMode") == nil, "a new seal starts safe: planted switches are removed")
    UserDefaults.app.set(true, forKey: "eyeHandsFull")
    expect(!EyeHands.fullAccess, "after that, an unsealed value still reads as off")
    EyeSealedSettings.resetForTests()
    EyeStore.resetTestDefaults()

    // The temp picture folder is never followed: a link put in its place is dropped, not what it points at.
    let decoy = EyeStore.home + "/decoy-\(UUID().uuidString.prefix(6))"
    try? FileManager.default.createDirectory(atPath: decoy, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: decoy + "/eye-keep.png", contents: Data([1]))
    FileManager.default.createFile(atPath: decoy + "/other.txt", contents: Data([2]))
    let tmp = EyeStore.supportDir + "/tmp-images"
    try? FileManager.default.removeItem(atPath: tmp)
    try? FileManager.default.createSymbolicLink(atPath: tmp, withDestinationPath: decoy)
    EyeStore.purgeTempImages()
    var isDir: ObjCBool = false
    let linkGone = (try? FileManager.default.destinationOfSymbolicLink(atPath: tmp)) == nil
    expect(linkGone && FileManager.default.fileExists(atPath: tmp, isDirectory: &isDir) && isDir.boolValue
           && FileManager.default.fileExists(atPath: decoy + "/eye-keep.png") && FileManager.default.fileExists(atPath: decoy + "/other.txt"),
           "a linked temp folder is replaced by a real one and the link's target is untouched")
    FileManager.default.createFile(atPath: tmp + "/eye-old.png", contents: Data([3]))
    FileManager.default.createFile(atPath: tmp + "/notes.txt", contents: Data([4]))
    EyeStore.purgeTempImages()
    expect(!FileManager.default.fileExists(atPath: tmp + "/eye-old.png") && FileManager.default.fileExists(atPath: tmp + "/notes.txt"),
           "purge removes only the app's own eye-*.png pictures")
    print("PASS: ScreenAndHands security (System Settings card in full access, AI Illuminati window block, EyeSealedSettings tamper fail-closed)")
}

// MARK: - Test 4: Core, Voice, History, Intents, Router, Tiles (#8)

func testCoreAndVoice() {
    // EyeHistoryStore persistence & reload
    let histURL = URL(fileURLWithPath: EyeStore.supportDir).appendingPathComponent("test-history.jsonl")
    try? FileManager.default.removeItem(at: histURL)
    let turnID = UUID()
    MainActor.assumeIsolated {
        let store = EyeHistoryStore(fileURL: { histURL })
        store.record(turnID: turnID, goal: "Open Safari", line: "Opened Safari", model: "Haiku 4.5")
        store.record(turnID: turnID, goal: nil, line: "Done")
        expect(store.entries.count == 1 && store.entries[0].lines == ["Opened Safari", "Done"], "EyeHistoryStore merges turn lines")
        let reloaded = EyeHistoryStore(fileURL: { histURL })
        expect(reloaded.entries.count == 1 && reloaded.entries[0].goal == "Open Safari" && reloaded.entries[0].model == "Haiku 4.5",
               "EyeHistoryStore reloads cleanly from history.jsonl")
        reloaded.clear()
        expect(reloaded.entries.isEmpty, "EyeHistoryStore.clear empties history")
    }

    // EyeTiles & EyeMotion
    var tiles = EyeTiles(width: 100, height: 40)
    expect(tiles.columns == 7 && tiles.rows == 3 && tiles.count == 21, "EyeTiles geometry")
    let base = tiles.versions
    _ = tiles.mark([1, 2, 8])
    expect(tiles.share(since: base) == 3.0 / 21.0, "EyeTiles changed share")

    // EyeIntents & EyeHands.plain
    let openClauses = EyeIntents.parse("open Safari", isApp: { $0.lowercased() == "safari" })
    expect(openClauses.count == 1, "EyeIntents parses 'open Safari'")
    let stopHeard = EyeSpeech.heard("멈춰")
    expect(stopHeard == .stop, "EyeSpeech recognizes Korean stop word")
    expect(EyeSpeech.heard("stop") == .stop, "EyeSpeech recognizes English stop word")

    // EyeKeymap loads bundled Resources/eye_keymap.json
    expect(!EyeKeymap.entries.isEmpty, "EyeKeymap loaded entries from Resources/eye_keymap.json")
    expect(EyeKeymap.answer("3 더하기 4") == "7" && EyeKeymap.answer("6 * 7") == "42", "EyeKeymap math answers")

    // EyeRouter multiple-choice scoring
    let scores = ScreenScores(scores: [ScreenScore(candidate: "A", logProb: -0.1), ScreenScore(candidate: "B", logProb: -3.0)], prefillMS: 2, totalMS: 5)
    expect(scores.best?.candidate == "A" && (scores.best?.share ?? 0) > 0.9, "ScreenScores softmax best")

    // EyeTrace excludes sensitive apps and protected own bundles
    expect(!EyeTrace.allowed(enabled: true, bundle: "com.apple.systempreferences", secure: false), "EyeTrace excludes System Settings")
    expect(!EyeTrace.allowed(enabled: true, bundle: EyeStore.illuminatiBundleID, secure: false), "EyeTrace excludes AI Illuminati")
    expect(!EyeTrace.allowed(enabled: true, bundle: "com.apple.Safari", secure: true), "EyeTrace excludes secure password fields")
    expect(EyeTrace.allowed(enabled: true, bundle: "com.apple.Safari", secure: false), "EyeTrace allows normal Safari when enabled")

    // EyePrompt examples map to EyeAnswerMap actions
    let rect = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let marks = EyeMarkSnapshot(appBundle: "com.apple.Safari", appPID: 1, display: rect,
                                marks: [EyeMark(number: 7, role: "AXTextField", label: "Search", box: CGRect(x: 100, y: 100, width: 200, height: 24))])
    let parsed = EyePrompt.parse("{\"action\": \"click_type\", \"mark\": 7, \"text\": \"hello\"}", screen: rect.size)
    expect(parsed.valid && EyeAnswerMap.action(parsed, screen: rect, marks: marks, apps: { _ in .none }) == .mark(7, label: "Search", right: false, double: false),
           "EyePrompt + EyeAnswerMap round-trip")
    print("PASS: Core & Voice (EyeHistoryStore, EyeTiles, EyeIntents, EyeSpeech, EyeKeymap, EyeRouter, EyeTrace, EyePrompt)")
}

// MARK: - Test 5: Hover Panel Rules & Offscreen Snapshot Render (#9)

func testHoverPanelRulesAndRender() {
    let icon = NSRect(x: 1200, y: 876, width: 24, height: 24)
    let panel = NSRect(x: 1012, y: 570, width: 400, height: 300)
    let onIcon = NSPoint(x: 1212, y: 888)
    let onPanel = NSPoint(x: 1100, y: 700)
    let away = NSPoint(x: 100, y: 100)

    var m = EyeHoverMachine()
    expect(m.tick(now: 0, mouse: onIcon, icon: icon, panel: .zero, blocked: false, suppressAutoOpen: false) == .wait, "initial rest waits")
    expect(m.tick(now: 0.14, mouse: onIcon, icon: icon, panel: .zero, blocked: false, suppressAutoOpen: false) == .wait, "before 0.15s still waits")
    // Working suppresses hover auto-open!
    expect(m.tick(now: 0.20, mouse: onIcon, icon: icon, panel: .zero, blocked: false, suppressAutoOpen: true) == .wait,
           "suppressAutoOpen prevents hover open while working")
    expect(m.tick(now: 0.25, mouse: onIcon, icon: icon, panel: .zero, blocked: false, suppressAutoOpen: false) == .wait, "resets rest timer after suppress")
    expect(m.tick(now: 0.41, mouse: onIcon, icon: icon, panel: .zero, blocked: false, suppressAutoOpen: false) == .open, "opens after 0.15s rest")
    m.opened(pinned: false)
    expect(m.tick(now: 0.50, mouse: onPanel, icon: icon, panel: panel, blocked: false, suppressAutoOpen: false) == .wait, "stays open on panel")
    expect(m.tick(now: 0.60, mouse: away, icon: icon, panel: panel, blocked: false, suppressAutoOpen: false) == .wait, "starts close delay")
    expect(m.tick(now: 0.96, mouse: away, icon: icon, panel: panel, blocked: false, suppressAutoOpen: false) == .close, "closes after 0.35s away")

    // Pin keeps panel open even when pointer moves away!
    m.opened(pinned: false)
    m.pin()
    expect(m.tick(now: 1.0, mouse: away, icon: icon, panel: panel, blocked: false, suppressAutoOpen: false) == .wait, "pinned panel never auto-closes")
    expect(m.tick(now: 5.0, mouse: away, icon: icon, panel: panel, blocked: false, suppressAutoOpen: false) == .wait, "pinned panel stays open indefinitely")
    m.closed(pointerOnIcon: true)
    expect(m.tick(now: 6.0, mouse: onIcon, icon: icon, panel: .zero, blocked: false, suppressAutoOpen: false) == .wait, "requires leaving icon after close on icon")
    expect(m.tick(now: 6.1, mouse: away, icon: icon, panel: .zero, blocked: false, suppressAutoOpen: false) == .stop, "leaving icon stops timer")

    // panelFrame clamps to screen
    let clamped = EyeHoverRules.panelFrame(size: NSSize(width: 400, height: 300),
                                           icon: NSRect(x: 1410, y: 876, width: 24, height: 24),
                                           screen: NSRect(x: 0, y: 0, width: 1440, height: 900))
    expect(clamped.maxX <= 1440 - EyeHoverRules.margin && clamped.width == 400, "panelFrame clamps inside screen right edge")

    // Offscreen SwiftUI render check of 400pt EyeHoverPanelView + menu bar icons
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        let eye = EyeController.shared
        let ctrl = EyeHoverPanelController.shared
        let view = EyeHoverPanelView(controller: ctrl, eye: eye, client: eye.client, history: eye.history)
        let hc = NSHostingController(rootView: view)
        hc.view.layoutSubtreeIfNeeded()
        let fit = hc.view.fittingSize
        expect(abs(fit.width - EyeHoverRules.panelWidth) <= 1.0 && fit.height >= 160 && fit.height <= 560,
               "EyeHoverPanelView fits 400pt width cleanly without clipping: \(fit)")
        if let outPath = ProcessInfo.processInfo.environment["EYE_PANEL_PREVIEW_OUT"], !outPath.isEmpty {
            EyeHands.setFullAccess(true)
            EyeFullAccess.record("Safari 열기", risky: false)
            _ = eye.history.record(turnID: UUID(), goal: "사파리 열어줘", line: "Safari를 열었어요", model: "Haiku 4.5")
            _ = eye.history.record(turnID: UUID(), goal: "다운로드 폴더 열어", line: "Finder에서 다운로드 열림", model: nil)
            let previewView = EyeHoverPanelView(controller: ctrl, eye: eye, client: eye.client, history: eye.history)
            let phc = NSHostingController(rootView: previewView)
            phc.view.layoutSubtreeIfNeeded()
            let pfit = phc.view.fittingSize
            phc.view.frame = NSRect(origin: .zero, size: pfit)
            phc.view.layoutSubtreeIfNeeded()
            if let rep = phc.view.bitmapImageRepForCachingDisplay(in: phc.view.bounds) {
                phc.view.cacheDisplay(in: phc.view.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: outPath))
                }
            }
            EyeHands.setFullAccess(false)
            eye.history.clear()
        }
        let img = eyeMenuBarIcon(state: .working(phase: 1.0), fullAccess: true)
        expect(img.size == NSSize(width: 22, height: 18) && !img.isTemplate, "fullAccess menu bar icon renders with red dot")
        let tmpl = eyeMenuBarIcon(state: .ready, fullAccess: false)
        expect(tmpl.isTemplate, "normal menu bar icon is monochrome template")
    }
    print("PASS: Hover panel rules & 400pt panel render check")
}

// MARK: - Test 6: 15-Minute Auto-Quit (Fake Clock) & Approval Coordinator (#10)

func testAutoQuitAndApproval() {
    var policy = EyeAutoQuitPolicy(duration: .min15, now: 1000)
    let idle = EyeAutoQuitPolicy.ActivitySnapshot()
    expect(!policy.shouldQuit(now: 1899, activity: idle), "does not quit before 15 minutes (899s)")
    expect(policy.shouldQuit(now: 1900, activity: idle), "quits at 15 minutes (900s) including silent mic standby")

    // Each active condition resets the idle timer
    for (label, snap) in [
        ("working", EyeAutoQuitPolicy.ActivitySnapshot(working: true)),
        ("speaking", EyeAutoQuitPolicy.ActivitySnapshot(speaking: true)),
        ("panelPinned", EyeAutoQuitPolicy.ActivitySnapshot(panelPinned: true)),
        ("hasDraft", EyeAutoQuitPolicy.ActivitySnapshot(hasDraft: true)),
        ("approvalOpen", EyeAutoQuitPolicy.ActivitySnapshot(approvalOpen: true)),
        ("benchWatching", EyeAutoQuitPolicy.ActivitySnapshot(benchWatching: true))
    ] {
        var p = EyeAutoQuitPolicy(duration: .min5, now: 0)
        expect(!p.shouldQuit(now: 400, activity: snap), "\(label) prevents auto-quit")
        expect(p.lastActiveAt == 400, "\(label) refreshes lastActiveAt")
        expect(!p.shouldQuit(now: 699, activity: idle), "\(label) extends idle window by full duration")
        expect(p.shouldQuit(now: 700, activity: idle), "quits 5 min after \(label) ends")
    }

    var never = EyeAutoQuitPolicy(duration: .never, now: 0)
    expect(!never.shouldQuit(now: 999_999, activity: idle), ".never never auto-quits")

    // ApprovalCoordinator test hook
    ApprovalCoordinator.shared.testDecider = { req in req.title == "AllowMe" }
    defer { ApprovalCoordinator.shared.testDecider = nil }
    expect(ApprovalCoordinator.shared.approve(MacControl.Approval(room: nil, title: "AllowMe", detail: "ok")), "approval allows when approved")
    expect(!ApprovalCoordinator.shared.approve(MacControl.Approval(room: nil, title: "DenyMe", detail: "no")), "approval denies when denied")
    print("PASS: Auto-quit (15 min fake clock) & ApprovalCoordinator")
}

// Run all tests
testIsolationAndMigration()
testModelHubClientAndRemoteBrain()
testModelHubAutoConnect()
testScreenAndHandsSecurity()
testCoreAndVoice()
testHoverPanelRulesAndRender()
testAutoQuitAndApproval()
// Ported from AI Illuminati's tools/tests (eye.swift, eye_intent/router/look/replay.swift): the same entry points.
MainActor.assumeIsolated {
    testEye()
    testEyeCloudCLI()
    testEyeRecovery()
    testEyeIntent()
    testEyeToolText()
}
print("PASS: Ported Eye tests (testEye, testEyeCloudCLI, testEyeRecovery, testEyeIntent, testEyeToolText)")
print("ALL EYE OF PROVIDENCE INDEPENDENT TESTS PASSED")
