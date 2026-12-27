import AppKit
import AVFoundation
import Speech
/// M8: the 40-task runner's door into Eye (tools/bench/eye_tasks/run.py). Off unless the user names a folder with
/// `defaults write local.aiilluminati eyeBenchInbox <folder>`; the folder must be the user's own, a real directory
/// that nobody else may write. When set, watches the folder even while Eye is off, writes ready.json every 1 s, and
/// turns Eye on automatically when request.json arrives (failing at once if Eye enters .failed). request.json carries
/// id, task, max_steps, goal or an audio path, and an optional per-task model name/id that never changes the saved menu
/// choice; Eye writes result.json (id, status, steps, error, model, timings) when the turn ends.
@MainActor final class EyeBenchInbox {
    static let key = "eyeBenchInbox"
    static let readyInterval: TimeInterval = 1.0
    struct Request: Equatable {
        let id: String, task: String, maxSteps: Int?, goal: String?, audio: String?, model: String?
        init(id: String, task: String, maxSteps: Int?, goal: String?, audio: String?, model: String? = nil) {
            self.id = id; self.task = task; self.maxSteps = maxSteps; self.goal = goal; self.audio = audio; self.model = model
        }
    }
    struct Status: Equatable {
        let eye: String       // "on", "off", "loading", "failed"
        let state: String
        let model: String?
        let why: String?
        let busy: Bool
    }

    /// A request file's contents, or nil when it is not one (no id, neither or both of goal and audio, bad model field).
    nonisolated static func request(_ data: Data) -> Request? {
        guard data.count < 65_536, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String, !id.isEmpty, id.count <= 64 else { return nil }
        let goal = (json["goal"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(2000)) }
        let audio = json["audio"] as? String
        guard (goal == nil) != (audio == nil), audio.map({ $0.hasPrefix("/") }) ?? true else { return nil }
        let model: String?
        if let raw = json["model"], !(raw is NSNull) {
            guard let text = raw as? String else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count <= 128 else { return nil }
            model = trimmed.isEmpty ? nil : trimmed
        } else {
            model = nil
        }
        return Request(id: id, task: json["task"] as? String ?? "", maxSteps: (json["max_steps"] as? NSNumber)?.intValue,
                       goal: goal, audio: audio, model: model)
    }
    /// The result for a finished turn.
    nonisolated static func result(_ request: Request, turn: EyeTurn) -> [String: Any] {
        let status: String, error: String?
        switch turn.outcome {
        case .done: status = "finished"; error = nil
        case .answered, .asked, .shown: status = "answered"; error = nil
        case .unverified(let s): status = "unverified"; error = s
        case .partial(let s): status = "partial"; error = s
        case .waitingForUser(let s): status = "blocked"; error = s
        case .failed(let s): status = "failed"; error = s
        case .stopped(let s): status = "cancelled"; error = s.isEmpty ? nil : s
        case .working, .card: status = "timeout"; error = nil
        }
        var out: [String: Any] = ["id": request.id, "status": status, "line": turn.outcome.line, "heard": turn.corrected ?? turn.heard,
                                  "steps": turn.understood.filter { $0.state == .done }.count,
                                  "timings": ["ms": Int(((turn.ended ?? Date()).timeIntervalSince(turn.started)) * 1000)]]
        if let error { out["error"] = error }
        if let model = turn.model { out["model"] = model }
        return out
    }
    /// The ready.json payload: current timestamp, eye state, state text, step model, failure reason or null, busy flag.
    nonisolated static func readyPayload(_ status: Status, busy: Bool, at: Date = Date()) -> [String: Any] {
        [
            "at": ISO8601DateFormatter().string(from: at),
            "eye": status.eye,
            "state": status.state,
            "model": status.model ?? NSNull(),
            "why": status.why ?? NSNull(),
            "busy": status.busy || busy,
        ]
    }
    /// A folder only the user may write, not a link.
    nonisolated static func safeFolder(_ path: String) -> URL? {
        guard path.hasPrefix("/"), let a = try? FileManager.default.attributesOfItem(atPath: path),
              a[.type] as? FileAttributeType == .typeDirectory, (a[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let mode = (a[.posixPermissions] as? NSNumber)?.intValue, mode & 0o022 == 0 else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
    /// A regular file of the user's, not a link.
    nonisolated static func safeFile(_ url: URL) -> Bool {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        return a[.type] as? FileAttributeType == .typeRegular && (a[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
    }

    private var timer: Timer?
    private var defaultsWatch: NSObjectProtocol?
    private var watching = false
    private var taken: String?
    private var awaitingStart: (request: Request, folder: URL)?
    private var pending: (request: Request, turn: UUID)?
    private var transcribing = false
    private var lastReadyAt = Date.distantPast
    private let status: () -> Status
    private let turnOn: () -> Void
    private let beginModel: (String) -> String?
    private let endModel: () -> Void
    private let submit: (String, Bool) -> UUID?
    private let turn: (UUID) -> EyeTurn?
    private let defaults: UserDefaults
    private let now: () -> Date

    var isBusy: Bool { awaitingStart != nil || pending != nil || transcribing }
    var isWatching: Bool { watching && (defaults.string(forKey: Self.key).flatMap(Self.safeFolder) != nil) }

    init(status: @escaping () -> Status = { Status(eye: "on", state: "on", model: nil, why: nil, busy: false) },
         turnOn: @escaping () -> Void = {},
         beginModel: @escaping (String) -> String? = { _ in nil },
         endModel: @escaping () -> Void = {},
         submit: @escaping (String, Bool) -> UUID?,
         turn: @escaping (UUID) -> EyeTurn?,
         defaults: UserDefaults = .app,
         now: @escaping () -> Date = Date.init) {
        self.status = status
        self.turnOn = turnOn
        self.beginModel = beginModel
        self.endModel = endModel
        self.submit = submit
        self.turn = turn
        self.defaults = defaults
        self.now = now
    }

    /// Watches the named folder even while Eye is off; nothing when watching is disabled or the setting is absent.
    func update(watch: Bool) {
        watching = watch
        timer?.invalidate(); timer = nil
        if let defaultsWatch { NotificationCenter.default.removeObserver(defaultsWatch); self.defaultsWatch = nil }
        guard watch else {
            awaitingStart = nil; pending = nil; transcribing = false
            endModel()
            return
        }
        defaultsWatch = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reschedule() }
        }
        reschedule()
    }

    /// Called when Eye's state changes: advances any request waiting for startup and refreshes ready.json right away.
    func stateChanged() {
        guard watching else { return }
        if timer == nil { reschedule() }
        tick(forceReady: true)
    }

    private func reschedule() {
        guard watching else { return }
        timer?.invalidate(); timer = nil
        let active = defaults.string(forKey: Self.key) != nil
        // Active: poll inbox every 0.25 s and write ready.json every 1 s. Absent: check once a second for external
        // `defaults write` without touching disk or Eye.
        timer = Timer.scheduledTimer(withTimeInterval: active ? 0.25 : 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        if active { tick(forceReady: true) }
    }

    private func poll() {
        let active = defaults.string(forKey: Self.key) != nil
        if active, let timer, timer.timeInterval > 0.5 { reschedule(); return }
        if !active {
            if let timer, timer.timeInterval < 0.5 { reschedule() }
            return
        }
        tick(forceReady: false)
    }

    /// One cycle of ready.json + request/turn handling (internal for deterministic tests).
    func tick(forceReady: Bool = false) {
        guard let path = defaults.string(forKey: Self.key), let folder = Self.safeFolder(path) else { return }
        let currentNow = now()
        if forceReady || currentNow.timeIntervalSince(lastReadyAt) >= Self.readyInterval {
            writeReady(in: folder, at: currentNow)
        }
        if transcribing { return }
        if let (request, id) = pending {
            guard let turn = turn(id), turn.outcome.terminal else { return }
            pending = nil
            endModel()
            writeResult(Self.result(request, turn: turn), to: folder)
            writeReady(in: folder, at: now())
            return
        }
        if let waiting = awaitingStart {
            advanceStart(waiting)
            return
        }
        let file = folder.appendingPathComponent("request.json")
        guard Self.safeFile(file), let data = try? Data(contentsOf: file), let request = Self.request(data), request.id != taken else { return }
        taken = request.id
        if let audio = request.audio, !Self.safeFile(URL(fileURLWithPath: audio)) {
            return writeResult(["id": request.id, "status": "failed", "error": "audio file"], to: folder)
        }
        if let model = request.model, let why = beginModel(model) {
            return writeResult(["id": request.id, "status": "failed", "error": why], to: folder)
        }
        let current = status()
        if current.eye == "on" {
            dispatch(request, in: folder)
            return
        }
        awaitingStart = (request, folder)
        if current.eye == "off" || current.eye == "failed" {
            turnOn()
            guard awaitingStart?.request.id == request.id else { return }
            let after = status()
            if after.eye == "failed" {
                failStart(request, in: folder, error: after.why ?? "Eye failed to start")
            } else if after.eye == "off" {
                failStart(request, in: folder, error: after.state.isEmpty ? "Eye did not start" : after.state)
            } else if after.eye == "on" {
                awaitingStart = nil
                dispatch(request, in: folder)
            } else {
                writeReady(in: folder, at: now())
            }
        } else {
            writeReady(in: folder, at: now())
        }
    }

    private func advanceStart(_ waiting: (request: Request, folder: URL)) {
        let file = waiting.folder.appendingPathComponent("request.json")
        guard Self.safeFile(file), let again = try? Data(contentsOf: file), Self.request(again)?.id == waiting.request.id else {
            awaitingStart = nil
            endModel()
            return
        }
        let current = status()
        switch current.eye {
        case "on":
            awaitingStart = nil
            dispatch(waiting.request, in: waiting.folder)
        case "failed":
            failStart(waiting.request, in: waiting.folder, error: current.why ?? "Eye failed to start")
        case "off":
            failStart(waiting.request, in: waiting.folder, error: current.state.isEmpty ? "Eye turned off" : current.state)
        default:
            break
        }
    }

    private func failStart(_ request: Request, in folder: URL, error: String) {
        awaitingStart = nil
        endModel()
        writeResult(["id": request.id, "status": "failed", "error": error], to: folder)
        writeReady(in: folder, at: now())
    }

    private func dispatch(_ request: Request, in folder: URL) {
        if let goal = request.goal {
            guard let id = submit(goal, false) else {
                endModel()
                writeResult(["id": request.id, "status": "failed", "error": "not taken"], to: folder)
                return
            }
            if let done = turn(id), done.outcome.terminal {
                endModel()
                writeResult(Self.result(request, turn: done), to: folder)
            } else {
                pending = (request, id)
            }
            writeReady(in: folder, at: now())
        } else if let audio = request.audio {
            let url = URL(fileURLWithPath: audio)
            let file = folder.appendingPathComponent("request.json")
            guard Self.safeFile(url) else {
                endModel()
                return writeResult(["id": request.id, "status": "failed", "error": "audio file"], to: folder)
            }
            transcribing = true
            writeReady(in: folder, at: now())
            Task { @MainActor in
                let heard = await Self.transcribe(url)
                self.transcribing = false
                // The runner may have timed out and cleaned up meanwhile: only the request still waiting, while watched.
                guard self.watching, Self.safeFile(file), let again = try? Data(contentsOf: file),
                      Self.request(again)?.id == request.id else {
                    self.endModel()
                    return
                }
                guard let heard, !heard.isEmpty, let id = self.submit(heard, true) else {
                    self.endModel()
                    self.writeResult(["id": request.id, "status": "failed", "error": "nothing heard"], to: folder)
                    self.writeReady(in: folder, at: self.now())
                    return
                }
                if let done = self.turn(id), done.outcome.terminal {
                    self.endModel()
                    self.writeResult(Self.result(request, turn: done), to: folder)
                } else {
                    self.pending = (request, id)
                }
                self.writeReady(in: folder, at: self.now())
            }
        }
    }

    private func writeReady(in folder: URL, at timestamp: Date) {
        lastReadyAt = timestamp
        writeAtomic(Self.readyPayload(status(), busy: isBusy, at: timestamp), name: "ready.json", prefix: ".ready-", to: folder)
    }

    private func writeResult(_ result: [String: Any], to folder: URL) {
        writeAtomic(result, name: "result.json", prefix: ".result-", to: folder)
    }

    private func writeAtomic(_ object: [String: Any], name: String, prefix: String, to folder: URL) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        let temporary = folder.appendingPathComponent("\(prefix)\(UUID().uuidString).json")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if rename(temporary.path, folder.appendingPathComponent(name).path) != 0 { try? FileManager.default.removeItem(at: temporary) }
    }

    /// The audio file through Apple's on-device transcriber in the language Eye listens in (EyeVoice's, not the mic).
    static func transcribe(_ url: URL) async -> String? {
        guard #available(macOS 26.0, *), SpeechTranscriber.isAvailable else { return nil }
        let language = UserDefaults.app.string(forKey: "eyeVoiceLanguage") ?? EyeSpeech.languages[0].id
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)),
              let file = try? AVAudioFile(forReading: url) else { return nil }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        async let text: String = {
            var out = ""
            do { for try await result in transcriber.results where result.isFinal { out += String(result.text.characters) } } catch {}
            return out
        }()
        do { try await analyzer.start(inputAudioFile: file, finishAfterFile: true) } catch { return nil }
        return await text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
