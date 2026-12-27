import Foundation
import CoreGraphics
import AIAccounts
import AILocalization
import AIModels

// The local screen model: a small vision model on this Mac (app resources `mlx_eye`, run by mlx_cluster.py
// `serve --engine eye` in its own eye venv) that keeps one conversation about the screen. The app sends a keyframe of
// the whole screen, then only the parts that changed, and asks for one action at a time (POST /eye/…, mlx_eye/server.py).
// Its server is a local server entry like an MLX model (LocalServer.swift): while it is on it holds this Mac's local
// model place, so other local models are refused with LocalServer.pairBlock's words (a TODO waits instead of failing),
// and only its own Off, moving the model folder and quitting stop it (LocalServer.stopAll keeps it otherwise).
// It decides nothing about permissions: the app runs every action through MacControl's checks and cards.
public enum EyeEngine {
    static var port = 8091                     // tests move it
    static var address: String { "http://127.0.0.1:\(port)" }
    // The "eye" list of local_models.json (each with its measured profile), then vision models the user added for Eye
    // in the models window (AIModels, experimental until checked). The first is the default: the best full-screen
    // pointer on the M3 Pro fixture.
    public struct Entry: Codable, Equatable {
        public let title: String
        public let repo: String
        public let verified: Bool?
        public let profile: [String: Double]?
        let note: String?
        let noteKo: String?
        public var summary: String { L(noteKo ?? note ?? "", note ?? "") }
    }
    private struct CatalogFile: Codable { let eye: [Entry]? }
    // Kept in the app as well: the list on GitHub may be from an app before the "eye" key, and a file without it falls through.
    static let builtIn = [Entry(title: "Qwen3.5 2B", repo: "mlx-community/Qwen3.5-2B-4bit", verified: true,
                                profile: ["budget": 960, "contextCrop": 1, "rekeyShare": 0.35], note: nil, noteKo: nil)]
    public static var catalog: [Entry] {
        for url in [LocalModel.cachedCatalog, LocalModel.bundledCatalog].compactMap({ $0 }) {
            if let data = try? Data(contentsOf: url), let list = (try? JSONDecoder().decode(CatalogFile.self, from: data))?.eye, !list.isEmpty { return list }
        }
        return builtIn
    }
    public static var choices: [String] {
        var list = catalog.map(\.repo)
        for r in ModelStore.choices.added where r.engine == .eye && !list.contains(r.name) && MLXCluster.validRepo(r.name) { list.append(r.name) }
        return list
    }
    /// The model of the `eye.pointer` role; before roles, the `eyeModel` setting (moved into the role once and left as
    /// it is for an older app); else the first of the list.
    public static var model: String {
        get {
            ModelStore.migrate(.eyePointer, oldKey: "eyeModel", oldValue: UserDefaults.app.string(forKey: "eyeModel"), engine: .eye)
            let id = ModelStore.model(for: .eyePointer) ?? ""
            let prefix = ModelRecord.Engine.eye.rawValue + ":"
            let repo = id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : ""
            return MLXCluster.validRepo(repo) ? repo : choices[0]
        }
        set { ModelStore.set(.eyePointer, to: ModelRecord.id(.eye, newValue)) }
    }

    /// How the app feeds a model: the keyframe's image budget, whether a changed part is cropped with context around it
    /// (EyeTiles.context) or exactly, and the share of changed tiles that sends a new keyframe instead of parts.
    public struct Profile: Equatable {
        public var budget: Int
        public var contextCrop: Bool
        public var rekeyShare: Double
        public var measured: Bool               // false: a model the list has no measurement for (the defaults below)
        public var values: [String: Double] { ["budget": Double(budget), "contextCrop": contextCrop ? 1 : 0, "rekeyShare": rekeyShare] }
    }
    /// The list's measured values, with the user's changes from the models window on top. A model without any gets
    /// 1280 and exact crops, and the old rule for the re-key share: the app verifies local clicks and reacquires the full
    /// display for unverified coordinates; whole model-size parts are matched (0.8B is not 8B).
    public static func profile(_ repo: String) -> Profile {
        let entry = catalog.first { $0.repo == repo }
        var values = entry?.profile ?? [:]
        values.merge(ModelStore.choices.profiles[ModelRecord.id(.eye, repo)] ?? [:]) { _, mine in mine }
        let guessShare = !Set(repo.split(separator: "-")).isDisjoint(with: ["2B", "4B", "8B", "9B"]) ? 0.35 : 0.004
        return Profile(budget: values["budget"].map { Int($0) } ?? 1280, contextCrop: (values["contextCrop"] ?? 0) != 0,
                       rekeyShare: values["rekeyShare"] ?? guessShare,
                       measured: entry?.verified == true || ModelStore.choices.verified.contains(ModelRecord.id(.eye, repo)))
    }
    public static func rekeyShare(_ repo: String) -> Double { profile(repo).rekeyShare }

    private static let lock = NSLock()
    private static var running = false
    /// On: the server holds the local model place (from start until stop).
    public static var isOn: Bool { lock.withLock { running } }
    static func mark(_ on: Bool) { lock.withLock { running = on } }

    /// The eye venv is ready (mlx_cluster.py eye-setup).
    public static var engineReady: Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: MLXCluster.home)) ?? []
        return names.contains { $0.hasPrefix("eye-venv-") && FileManager.default.fileExists(atPath: MLXCluster.home + "/" + $0 + "/.ready") }
    }
    /// The model's files are in the Hugging Face cache: a snapshot, and no `.incomplete` blob a stopped download leaves.
    public static func modelReady(_ repo: String) -> Bool {
        let folder = MLXCluster.hub + "/models--" + repo.replacingOccurrences(of: "/", with: "--")
        let fm = FileManager.default
        return !((try? fm.contentsOfDirectory(atPath: folder + "/snapshots")) ?? []).filter { !$0.hasPrefix(".") }.isEmpty
            && !((try? fm.contentsOfDirectory(atPath: folder + "/blobs")) ?? []).contains { $0.hasSuffix(".incomplete") }
    }

    /// Makes the eye venv (mlx-vlm, a few minutes and about 1.5 GB the first time). nil when done, else why not.
    public static func install(progress: @escaping (String) -> Void) -> String? {
        let result = MLXCluster.run(["eye-setup"], timeout: 3600) { line in
            switch line["step"] as? String {
            case "venv"?: progress(L("venv 만드는 중", "Making the venv"))
            case "pip"?: progress(L("mlx-vlm 받는 중 (몇 분)", "Downloading mlx-vlm (a few minutes)"))
            case "test"?: progress(L("자가 시험 중", "Self test"))
            default: break
            }
        }
        if let why = result.last?["here_error"] as? String { return why }
        return result.last?["here"] is String ? nil : result.error ?? L("설치하지 못했어요.", "Could not install.")
    }

    public static func pull(_ repo: String, cancellation: DebateCancellation, progress: @escaping (Double?) -> Void) -> String? {
        MLXCluster.pull(repo, revision: nil, pair: false, cancellation: cancellation) { _, fraction in progress(fraction) }
    }

    static func command(repo: String) -> String {
        let quoted = "'" + repo.replacingOccurrences(of: "'", with: "") + "'"
        return "exec \"$AI_ILLUMINATI_PYTHON\" \"$AI_ILLUMINATI_MLX\" serve --engine eye --model \(quoted) --port \(port)"
    }
    static func account(_ repo: String) -> Account {
        var account = LocalServer.account(title: L("화면 모델 · ", "Screen model · ") + LocalServer.title(for: repo), address: address, model: repo, command: command(repo: repo))
        account.id = "mlx-eye-" + repo.replacingOccurrences(of: "/", with: "--")   // also the log file's name
        return account
    }
    static func owns(_ account: Account?) -> Bool { account?.server.flatMap(LocalServer.address) == address }

    /// Starts the server with `model` (other local models leave memory first) and keeps it until `stop`. nil when it
    /// answers, else why not.
    /// `repo`: another model than the role's (the models window's check of an added model).
    public static func start(repo picked: String? = nil, cancellation: DebateCancellation?, progress: ((String) -> Void)?) -> String? {
        guard LocalModel.enabled else {
            return L("내 Mac 모델이 꺼져 있어요. 메뉴 막대나 설정에서 켤 수 있어요.", "Models on this Mac are turned off. Turn them on from the menu bar or Settings.")
        }
        guard engineReady else { return L("화면 모델 엔진이 아직 없어요. 모델 › 화면 모델에서 [엔진 설치]를 눌러 주세요.", "The screen model engine is not installed. Press Install Engine in Models › Screen Models.") }
        let repo = picked ?? model
        guard modelReady(repo) else { return L("\(repo) 모델이 이 Mac에 없어요. 모델 › 화면 모델에서 받아 주세요.", "\(repo) is not on this Mac. Get it in Models › Screen Models.") }
        // The local model's turn: an answer of another chat finishes first.
        let deadline = Date().addingTimeInterval(LocalServer.startTimeout)
        while LocalModel.gate.wait(timeout: .now() + 0.2) == .timedOut {
            if cancellation?.isCancelled == true { return "Cancelled" }
            if Date() > deadline { return L("다른 대화의 로컬 모델이 끝나지 않았어요.", "The local model did not finish another chat.") }
        }
        defer { LocalModel.gate.signal() }
        ModelStore.touch(ModelRecord.id(.eye, repo))
        let account = account(repo)
        if let why = LocalServer.pairBlock(for: account) { return why }
        LocalModel.unloadOllama()
        LocalServer.stopAll(except: address)
        progress?(L("화면 모델을 켜는 중", "Starting the screen model"))
        if let why = LocalServer.ensure(account, cancellation: cancellation, deadline: deadline, progress: { p in
            if case .activity(let text) = p { progress?(text) }
        }) { return why }
        guard let info = server(), info["id"] as? String == repo else {
            LocalServer.stop(address)
            return L("\(port)번 포트에 화면 모델 서버가 아닌 다른 서버가 있어요.", "Another server, not the screen model server, answers on port \(port).")
        }
        LocalServer.holdOn(address)
        mark(true)
        return nil
    }

    /// Ends the server and gives the local model place back.
    public static func stop() {
        mark(false)
        LocalServer.stop(address)
    }

    static func server() -> [String: Any]? {
        guard let url = URL(string: address + "/v1/models"), let data = LocalModel.fetch(URLRequest(url: url), timeout: 3),
              let list = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["data"] as? [[String: Any]] else { return nil }
        return list.first { $0["kind"] as? String == "eye" }
    }

    // MARK: Steps

    public struct Failure: Error, Equatable { public let message: String }

    /// What a keyframe or a change cost.
    public struct Fed: Equatable {
        public let tokens: Int                 // the conversation's length now
        public let visionMS: Int, prefillMS: Int
        public let unitPoints: Double?         // keyframe: points per image token side (changes snap to it)
        public let needKeyframe: Bool          // pre-feed context guard: near max_context - 2000
        public let skipped: Bool               // coalesced background update superseded by a newer one
    }

    public enum Priority: String {
        case normal, speechStart = "speech_start", preAction = "pre_action", appChange = "app_change", background
    }

    /// One decision. mark: numbered screen target (#1..#25); x, y: 0…1000 across and down the screen; point: screen points.
    public struct Answer: Equatable {
        public let action: String              // click, double_click, right_click, scroll, type, key, wait, done, ask
        public let mark: Int?
        public let x: Double?, y: Double?
        public let point: CGPoint?
        public let destination: CGPoint?
        public let direction: String?
        public let keys: String?
        public let text: String?
        public var url: String? = nil          // open_url's address (8/9: the cloud's; the local model has no open_url)
        public let valid: Bool                 // false: the model's answer did not fit and counts as wait
        public let raw: String
        public let prefillMS: Int, decodeMS: Int
        public let totalMS: Int
        public let needKeyframe: Bool          // the conversation is near its limit
        static func from(_ json: [String: Any]) -> Answer {
            let action = json["action"] as? [String: Any] ?? [:]
            let point = (json["point"] as? [NSNumber]).flatMap { $0.count == 2 ? CGPoint(x: $0[0].doubleValue, y: $0[1].doubleValue) : nil }
            let destination = (json["destination"] as? [NSNumber]).flatMap { $0.count == 2 ? CGPoint(x: $0[0].doubleValue, y: $0[1].doubleValue) : nil }
            return Answer(action: action["do"] as? String ?? "wait", mark: (action["mark"] as? NSNumber)?.intValue,
                          x: (action["x"] as? NSNumber)?.doubleValue, y: (action["y"] as? NSNumber)?.doubleValue,
                          point: point, destination: destination, direction: action["dir"] as? String,
                          keys: action["keys"] as? String, text: action["text"] as? String, valid: json["valid"] as? Bool ?? false,
                          raw: json["text"] as? String ?? "", prefillMS: (json["prefill_ms"] as? NSNumber)?.intValue ?? 0,
                          decodeMS: (json["decode_ms"] as? NSNumber)?.intValue ?? 0, totalMS: (json["total_ms"] as? NSNumber)?.intValue ?? 0,
                          needKeyframe: json["need_keyframe"] as? Bool ?? false)
        }
    }

    /// The whole screen (a PNG at points, `screen` its size): the conversation starts again from it.
    public static func keyframe(png: Data, screen: CGSize, note: String = "", budget: Int = 1280,
                                priority: Priority = .normal, instructions: String = "",
                                saveCheckpoint: String? = nil) -> Result<Fed, Failure> {
        keyframe(png: png, screen: screen, note: note, budget: budget, priority: priority, instructions: instructions,
                 saveCheckpoint: saveCheckpoint, cancel: nil)
    }
    static func keyframe(png: Data, screen: CGSize, note: String = "", budget: Int = 1280,
                         priority: Priority = .normal, instructions: String = "",
                         saveCheckpoint: String? = nil, cancel: DebateCancellation?) -> Result<Fed, Failure> {
        var body: [String: Any] = ["image": png.base64EncodedString(), "screen": [screen.width, screen.height],
                                   "note": note, "budget": budget, "priority": priority.rawValue]
        if !instructions.isEmpty { body["instructions"] = instructions }
        if let saveCheckpoint { body["save_checkpoint"] = saveCheckpoint }
        return post("/eye/keyframe", body, timeout: 60, cancel: cancel).map(fed)
    }
    /// Parts that changed (PNGs at points and their rectangles on the screen, top-left origin).
    public static func delta(_ crops: [(png: Data, rect: CGRect)], note: String = "",
                             priority: Priority = .normal, budget: Int = 640, allowMulti: Bool = false,
                             saveCheckpoint: String? = nil) -> Result<Fed, Failure> {
        delta(crops, note: note, priority: priority, budget: budget, allowMulti: allowMulti, saveCheckpoint: saveCheckpoint, cancel: nil)
    }
    static func delta(_ crops: [(png: Data, rect: CGRect)], note: String = "",
                      priority: Priority = .normal, budget: Int = 640, allowMulti: Bool = false,
                      saveCheckpoint: String? = nil, cancel: DebateCancellation?) -> Result<Fed, Failure> {
        let list = crops.map { ["image": $0.png.base64EncodedString(), "rect": [$0.rect.minX, $0.rect.minY, $0.rect.width, $0.rect.height]] as [String: Any] }
        var body: [String: Any] = ["crops": list, "note": note, "priority": priority.rawValue,
                                   "budget": budget, "allow_multi": allowMulti]
        if let saveCheckpoint { body["save_checkpoint"] = saveCheckpoint }
        return post("/eye/delta", body, timeout: 30, cancel: cancel).map(fed)
    }
    public static func decide(goal: String?, note: String = "", maxTokens: Int = 64,
                              fromCheckpoint: String? = nil, restoreAfter: Bool = false) -> Result<Answer, Failure> {
        decide(goal: goal, note: note, maxTokens: maxTokens, fromCheckpoint: fromCheckpoint, restoreAfter: restoreAfter, cancel: nil)
    }
    static func decide(goal: String?, note: String = "", maxTokens: Int = 64,
                       fromCheckpoint: String? = nil, restoreAfter: Bool = false,
                       cancel: DebateCancellation?) -> Result<Answer, Failure> {
        var body: [String: Any] = ["goal": goal ?? "", "note": note, "max_tokens": maxTokens, "restore_after": restoreAfter]
        if let fromCheckpoint { body["from_checkpoint"] = fromCheckpoint }
        return post("/eye/decide", body, timeout: 30, cancel: cancel).map(Answer.from)
    }
    public static func checkpoint(_ name: String = "clean") -> Result<Int, Failure> { checkpoint(name, cancel: nil) }
    static func checkpoint(_ name: String = "clean", cancel: DebateCancellation?) -> Result<Int, Failure> {
        post("/eye/checkpoint", ["name": name], timeout: 10, cancel: cancel).map { ($0["tokens"] as? NSNumber)?.intValue ?? 0 }
    }
    public static func restore(_ name: String = "clean") -> Result<Int, Failure> { restore(name, cancel: nil) }
    static func restore(_ name: String = "clean", cancel: DebateCancellation?) -> Result<Int, Failure> {
        post("/eye/restore", ["name": name], timeout: 10, cancel: cancel).map { ($0["tokens"] as? NSNumber)?.intValue ?? 0 }
    }
    public static func reset() { _ = post("/eye/reset", [:], timeout: 5) }

    static func fed(_ json: [String: Any]) -> Fed {
        Fed(tokens: (json["tokens"] as? NSNumber)?.intValue ?? 0, visionMS: (json["vision_ms"] as? NSNumber)?.intValue ?? 0,
            prefillMS: (json["prefill_ms"] as? NSNumber)?.intValue ?? 0, unitPoints: (json["unit_pt"] as? NSNumber)?.doubleValue,
            needKeyframe: json["need_keyframe"] as? Bool ?? false, skipped: json["skipped"] as? Bool ?? false)
    }

    static func post(_ path: String, _ body: [String: Any], timeout: TimeInterval,
                     cancel: DebateCancellation? = nil) -> Result<[String: Any], Failure> {
        if cancel?.isCancelled == true { return .failure(Failure(message: "Cancelled")) }
        guard let url = URL(string: address + path), let data = try? JSONSerialization.data(withJSONObject: body) else {
            return .failure(Failure(message: "bad request"))
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The token the server wrote when it started (mlx_eye/server.py): no web page can drive it.
        request.setValue((try? String(contentsOfFile: MLXCluster.home + "/eye.token", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                         forHTTPHeaderField: "X-Eye-Token")
        request.httpBody = data
        let done = DispatchSemaphore(value: 0)
        var result: Result<[String: Any], Failure> = .failure(Failure(message: L("화면 모델 서버가 답하지 않았어요.", "The screen model server did not answer.")))
        let task = URLSession(configuration: .ephemeral).dataTask(with: request) { data, response, error in
            defer { done.signal() }
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200, let json { result = .success(json); return }
            let message = (json?["error"] as? [String: Any])?["message"] as? String ?? error?.localizedDescription
            result = .failure(Failure(message: message ?? "HTTP \(status)"))
        }
        cancel?.onCancel { task.cancel() }
        task.resume()
        if done.wait(timeout: .now() + timeout + 1) == .timedOut { task.cancel(); done.wait() }   // a cancel calls back at once
        if cancel?.isCancelled == true { return .failure(Failure(message: "Cancelled")) }
        return result
    }
}
