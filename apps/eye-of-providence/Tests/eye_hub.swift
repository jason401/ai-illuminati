import AppKit
import ImageIO
import Darwin

// The ported Eye tests' AI Illuminati: a scripted modelhub.sock (FakeModelHubServer with `script`) and a client connected
// to it. Where AI Illuminati's tests drove a fake `claude` CLI (tools/tests/fake_claude.py) through Answerer, the Eye app
// only ever sends `infer.run` to ModelHub, so `steps` gives each infer.run its reply in call order: the same texts and
// streamed pieces the fake CLI wrote, a hang (the model never answers: the server times out, or the client cancels), or
// a whole reply without chunks (ChatGPT's way). models.list comes from `accounts`/`models`/`excluded`; screen.session.*
// answers from `profiles`/`feed`/`decide`/`score`. Everything lives under EYE_TEST_HOME and goes when `stop` runs.
final class EyeTestHub: @unchecked Sendable {
    enum End { case finish, hang, whole }
    struct Step {
        var pieces: [(text: String, pause: Double)]
        var end: End
        var hang: Double = 1.0          // a hung model: the server answers `timeout` after this (its timeoutSec in real life)
    }
    struct Picture { let path: String?; let mode: Int; let folderMode: Int; let bytes: Int }
    struct Call {
        let n: Int
        let prompt: String
        let accountID: String?, model: String?, effort: String?
        let pictures: [Picture]
        let ephemeral: Bool?, stream: Bool?
        let purpose: String?, callerID: String?
        let timeoutSec: Double?
        var cancelled = false            // the client sent `cancel` for it
        var ended = false                // the server finished it (no hung request left)
    }

    let dir: String, sock: String
    let server: FakeModelHubServer
    let client: ModelHubClient
    private let lock = NSLock()
    private var queue: [Step] = []
    private var made: [Call] = []
    private var cancels = 0
    private var lastPick: [String: Any] = [:]
    var pickParams: [String: Any] { lock.withLock { lastPick } }
    var pickOverride: Result<[String: Any], ModelHubClientError>? {
        get { lock.withLock { forced } }
        set { lock.withLock { forced = newValue } }
    }
    private var forced: Result<[String: Any], ModelHubClientError>?
    // models.list / status
    var accounts: [[String: Any]] { get { lock.withLock { _accounts } } set { lock.withLock { _accounts = newValue } } }
    var models: [[String: Any]] { get { lock.withLock { _models } } set { lock.withLock { _models = newValue } } }
    var excluded: [[String: Any]] { get { lock.withLock { _excluded } } set { lock.withLock { _excluded = newValue } } }
    var online: Bool { get { lock.withLock { _online } } set { lock.withLock { _online = newValue } } }
    private var _accounts: [[String: Any]] = [], _models: [[String: Any]] = [], _excluded: [[String: Any]] = [], _online = true
    // screen.session.*: the profile per local record id ("" for no ref: the server's default), what decide/keyframe answer
    var profiles: [String: [String: Any]] = [
        "": ["budget": 960, "contextCrop": true, "rekeyShare": 0.35, "measured": true],
        "eye:mlx-community/Qwen3.5-2B-4bit": ["budget": 960, "contextCrop": true, "rekeyShare": 0.35, "measured": true],
        "eye:mlx-community/Qwen3.5-4B-4bit": ["budget": 1280, "contextCrop": false, "rekeyShare": 0.35, "measured": true],
        "eye:mlx-community/Qwen3.5-0.8B-4bit": ["budget": 1280, "contextCrop": false, "rekeyShare": 0.004, "measured": true],
    ]
    var feed: [String: Any] = ["tokens": 88, "visionMS": 6, "prefillMS": 9, "needKeyframe": false, "skipped": false]
    var decide: [String: Any] = ["action": "wait", "valid": false, "raw": "", "prefillMS": 0, "decodeMS": 0, "totalMS": 0, "needKeyframe": false]
    var score: Result<[String: Any], ModelHubClientError> = .failure(ModelHubClientError(ModelHubErrorCode.unsupported, "unsupported"))
    private(set) var sessions: [(op: String, params: [String: Any])] = []

    init() {
        let fm = FileManager.default
        var base = EyeStore.home + "/hub-" + UUID().uuidString.prefix(8)
        if (base + "/modelhub.sock").utf8.count > 100 { base = NSTemporaryDirectory() + "eye-hub-" + UUID().uuidString.prefix(8) }
        try? fm.createDirectory(atPath: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        dir = base
        sock = base + "/modelhub.sock"
        server = FakeModelHubServer(socketPath: sock)
        client = ModelHubClient(socketPath: { [sock] in sock }, appName: "Eye of Providence", tokenStore: ModelHubTokenStore(useRealKeychain: false))
        server.script = { [weak self] op, params, reply, cancelled in self?.answer(op, params, reply, cancelled) ?? false }
        server.start()
        if case .failure(let e) = client.connectNow(timeout: 5) { expect(false, "the fake ModelHub connects: \(e)") }
    }

    func stop() {
        client.disconnect()
        server.stop()
        try? FileManager.default.removeItem(atPath: dir)
    }

    // MARK: Scenario (fake_claude.py's scenario.json)

    /// The replies, in call order: a text (finish) or nil (no answer: it hangs until the server times out or it is cancelled).
    func scenario(_ replies: [String?]) {
        steps(replies.map { $0.map { Step(pieces: [($0, 0)], end: .finish) } ?? Step(pieces: [], end: .hang) })
    }
    /// The calls' steps; the record of earlier calls is cleared, as the fake CLI's calls folder was.
    func steps(_ steps: [Step]) {
        lock.withLock { queue = steps; made = []; cancels = 0 }
    }
    func calls() -> [Call] { lock.withLock { made } }
    var cancelled: Int { lock.withLock { cancels } }

    /// models.list and status again, waited until the client shows them (it publishes on the main thread).
    @MainActor func refresh() {
        guard case .success(let snap) = client.fetchModels(), case .success(let status) = client.fetchStatus() else {
            return expect(false, "the fake ModelHub answers models.list and status")
        }
        eyeSpin(3) { self.client.snapshot == snap && self.client.hubStatus == status }
    }

    /// An Eye on this hub with its own history file (never EyeController.shared, never the real history).
    @MainActor func makeEye() -> EyeController {
        let file = URL(fileURLWithPath: dir).appendingPathComponent("history-\(UUID().uuidString.prefix(6)).jsonl")
        return EyeController(client: client, history: EyeHistoryStore(fileURL: { file }))
    }

    // MARK: Catalog rows

    static func account(_ id: String, _ provider: String, _ name: String, school: Bool = false) -> [String: Any] {
        ["id": id, "provider": provider, "name": name, "isSchool": school, "isLocal": provider == "ollama"]
    }
    static func cloud(_ account: String, _ model: String, title: String? = nil, tier: String, company: String = "claude",
                      unusable: String? = nil) -> [String: Any] {
        var row: [String: Any] = ["ref": ["kind": "cloud", "accountId": account, "model": model, "effort": "low"],
                                  "title": title ?? model, "shortTitle": title ?? model, "kind": "cloud", "company": company,
                                  "tier": tier, "abilities": ["vision", "ephemeral", "streams"], "personal": true, "pair": false]
        if let unusable { row["unusable"] = unusable }
        return row
    }
    static func local(_ repo: String, unusable: String? = nil) -> [String: Any] {
        var row: [String: Any] = ["ref": ["kind": "local", "recordId": "eye:" + repo], "title": ModelRecord.shortTitle(repo),
                                  "shortTitle": ModelRecord.shortTitle(repo), "kind": "local", "company": "local", "tier": "small",
                                  "abilities": ["vision", "ephemeral"], "personal": true, "pair": false]
        if let unusable { row["unusable"] = unusable }
        return row
    }

    // MARK: The server's side

    private func answer(_ op: String, _ p: [String: Any], _ reply: ([String: Any]) -> Void, _ cancelled: () -> Bool) -> Bool {
        switch op {
        case "status":
            reply(["type": "ok", "data": ["online": online, "screenEngineReady": true, "screenIsOn": false,
                                          "defaultScreenModel": ["kind": "local", "recordId": "eye:mlx-community/Qwen3.5-2B-4bit"]]])
        case "models.list":
            let (a, m, x) = lock.withLock { (_accounts, _models, _excluded) }
            reply(["type": "ok", "data": ["accounts": a, "models": m, "excluded": x]])
        case "models.pick":
            lock.withLock { lastPick = p }
            let allowed = p["allowed"] as? [String] ?? []
            let tier = (p["choice"] as? [String: Any])?["tier"] as? String
            let override = pickOverride
            if case .failure(let error) = override {
                reply(["type": "error", "code": error.code, "message": error.message])
                return true
            }
            let pick = (try? override?.get()) ?? models.first { row in
                guard let ref = row["ref"] as? [String: Any], let id = ref["accountId"] as? String else { return false }
                return allowed.contains(id) && row["tier"] as? String == tier && row["unusable"] == nil
            }
            if let pick { reply(["type": "ok", "data": ["status": "picked", "picked": pick]]) }
            else { reply(["type": "ok", "data": ["status": "none"]]) }
        case "infer.run":
            run(p, reply, cancelled)
        case "screen.session.start":
            lock.withLock { sessions.append((op, p)) }
            let record = ((p["ref"] as? [String: Any])?["recordId"] as? String) ?? ""
            reply(["type": "progress", "text": "loading"])
            var data: [String: Any] = ["sessionId": p["sessionId"] ?? ""]
            if let profile = lock.withLock({ profiles[record] }) { data["profile"] = profile }
            reply(["type": "ok", "data": data])
        case "screen.session.keyframe", "screen.session.delta":
            lock.withLock { sessions.append((op, p)) }
            reply(["type": "ok", "data": lock.withLock { feed }])
        case "screen.session.decide":
            lock.withLock { sessions.append((op, p)) }
            reply(["type": "ok", "data": lock.withLock { decide }])
        case "screen.session.score":
            lock.withLock { sessions.append((op, p)) }
            switch lock.withLock({ score }) {
            case .success(let data): reply(["type": "ok", "data": data])
            case .failure(let e): reply(["type": "error", "code": e.code, "message": e.message])
            }
        default:
            return false
        }
        return true
    }

    /// One infer.run as AI Illuminati's server runs a CLI: events, the reply so far as a chunk after each piece (only when
    /// the call asked to stream), then ok with the whole text; a hang ends in `timeout` or, once the client cancels, `cancelled`.
    private func run(_ p: [String: Any], _ reply: ([String: Any]) -> Void, _ cancelled: () -> Bool) {
        let fm = FileManager.default
        func mode(_ path: String) -> Int { ((try? fm.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1 }
        let pictures: [Picture] = (p["images"] as? [[String: Any]] ?? []).map { img in
            if let path = img["path"] as? String {
                return Picture(path: path, mode: mode(path), folderMode: mode((path as NSString).deletingLastPathComponent),
                               bytes: (try? Data(contentsOf: URL(fileURLWithPath: path)))?.count ?? 0)
            }
            return Picture(path: nil, mode: -1, folderMode: -1, bytes: (img["base64"] as? String).flatMap { Data(base64Encoded: $0) }?.count ?? 0)
        }
        let ref = p["ref"] as? [String: Any] ?? [:]
        let (n, step): (Int, Step?) = lock.withLock {
            made.append(Call(n: made.count, prompt: p["prompt"] as? String ?? "", accountID: ref["accountId"] as? String,
                             model: ref["model"] as? String, effort: ref["effort"] as? String, pictures: pictures,
                             ephemeral: p["ephemeral"] as? Bool, stream: p["stream"] as? Bool, purpose: p["purpose"] as? String,
                             callerID: p["callerId"] as? String, timeoutSec: p["timeoutSec"] as? Double))
            return (made.count - 1, queue.isEmpty ? nil : queue.removeFirst())
        }
        defer { lock.withLock { made[n].ended = true } }
        guard let step else { return reply(["type": "error", "code": "failed", "message": "no scripted reply"]) }
        let streams = p["stream"] as? Bool ?? true
        func stopped() -> Bool {
            guard cancelled() else { return false }
            lock.withLock { made[n].cancelled = true; cancels += 1 }
            reply(["type": "error", "code": "cancelled", "message": "Cancelled"])
            return true
        }
        func wait(_ seconds: Double) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if stopped() { return false }; Thread.sleep(forTimeInterval: 0.01) }
            return !stopped()
        }
        reply(["type": "event", "name": "launch"])
        var text = ""
        for (i, piece) in step.pieces.enumerated() {
            guard wait(piece.pause) else { return }
            text += piece.text
            // As AI Illuminati's server: each chunk is the reply so far (Answerer's onText gives the whole text each time).
            if streams && step.end != .whole { reply(["type": "chunk", "text": text]) }
            if i == 0 { reply(["type": "event", "name": "first"]) }
        }
        switch step.end {
        case .finish, .whole:
            reply(["type": "event", "name": "result"])
            reply(["type": "ok", "data": ["text": text, "model": ref["model"] ?? ""]])
        case .hang:
            guard wait(min(step.hang, p["timeoutSec"] as? Double ?? 120)) else { return }
            reply(["type": "error", "code": ModelHubErrorCode.timeout, "message": "Model request timed out"])
        }
    }
}

@MainActor func eyeSelectCloud(_ eye: EyeController) -> String? {
    var result: String?, finished = false
    Task { @MainActor in
        result = await eye.selectCloud()
        finished = true
    }
    eyeSpin(5) { finished }
    expect(finished, "cloud selection completed")
    return result
}

/// Runs the main run loop (main-actor tasks, the client's published values) until `done` or `seconds` pass.
func eyeSpin(_ seconds: TimeInterval, until done: () -> Bool) {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline && !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
}

/// A PNG of noise: big enough (over 256 KB) that the client hands it over as a 0600 file, as the old CLI got its picture.
func eyeNoisePNG(width: Int = 480, height: Int = 360) -> Data {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
    if let raw = ctx.data?.assumingMemoryBound(to: UInt8.self) {
        var seed: UInt32 = 0x1234_5678
        for i in 0..<(ctx.bytesPerRow * height) { seed = seed &* 1_664_525 &+ 1_013_904_223; raw[i] = UInt8(truncatingIfNeeded: seed >> 24) }
    }
    let data = NSMutableData()
    let out = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(out, ctx.makeImage()!, nil); CGImageDestinationFinalize(out)
    return data as Data
}

/// Starts a brain and waits for its answer (nil: started; else why not).
@MainActor func eyeStartBrain(_ brain: any EyeBrain, progress: @escaping @MainActor (String) -> Void = { _ in }) -> String? {
    var why: String?? = .none
    brain.start(progress: progress) { why = .some($0) }
    eyeSpin(5) { why != nil }
    return why ?? "did not start in time"
}
