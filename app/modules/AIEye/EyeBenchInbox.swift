import AppKit
import AVFoundation
import Speech
import AIAccounts
import AILocalization

/// M8: the 40-task runner's door into Eye (tools/bench/eye_tasks/run.py). Off unless the user names a folder with
/// `defaults write local.aiilluminati eyeBenchInbox <folder>`; the folder must be the user's own, a real directory
/// that nobody else may write. The runner puts one request.json there (id, task, max_steps, goal or an audio path);
/// Eye takes it as a typed goal or, for audio, as what it hears, and writes result.json (id, status, steps, error,
/// timings) when the turn ends. Eye's own checks and cards apply as for any request.
@MainActor final class EyeBenchInbox {
    static let key = "eyeBenchInbox"
    struct Request: Equatable { let id: String, task: String, maxSteps: Int?, goal: String?, audio: String? }

    /// A request file's contents, or nil when it is not one (no id, neither or both of goal and audio).
    nonisolated static func request(_ data: Data) -> Request? {
        guard data.count < 65_536, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String, !id.isEmpty, id.count <= 64 else { return nil }
        let goal = (json["goal"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(2000)) }
        let audio = json["audio"] as? String
        guard (goal == nil) != (audio == nil), audio.map({ $0.hasPrefix("/") }) ?? true else { return nil }
        return Request(id: id, task: json["task"] as? String ?? "", maxSteps: (json["max_steps"] as? NSNumber)?.intValue, goal: goal, audio: audio)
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
    private var taken: String?
    private var pending: (request: Request, turn: UUID)?
    private var transcribing = false
    private let submit: (String, Bool) -> UUID?
    private let turn: (UUID) -> EyeTurn?

    init(submit: @escaping (String, Bool) -> UUID?, turn: @escaping (UUID) -> EyeTurn?) {
        self.submit = submit
        self.turn = turn
    }

    /// Watches the named folder while Eye is on; nothing when the setting is absent.
    func update(on: Bool) {
        timer?.invalidate(); timer = nil
        guard on, UserDefaults.app.string(forKey: Self.key) != nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        guard let path = UserDefaults.app.string(forKey: Self.key), let folder = Self.safeFolder(path) else { return }
        if transcribing { return }
        if let (request, id) = pending {
            guard let turn = turn(id), turn.outcome.terminal else { return }
            pending = nil
            write(Self.result(request, turn: turn), to: folder)
            return
        }
        let file = folder.appendingPathComponent("request.json")
        guard Self.safeFile(file), let data = try? Data(contentsOf: file), let request = Self.request(data), request.id != taken else { return }
        taken = request.id
        if let goal = request.goal {
            guard let id = submit(goal, false) else { return write(["id": request.id, "status": "failed", "error": "not taken"], to: folder) }
            pending = (request, id)
        } else if let audio = request.audio {
            let url = URL(fileURLWithPath: audio)
            guard Self.safeFile(url) else { return write(["id": request.id, "status": "failed", "error": "audio file"], to: folder) }
            transcribing = true
            Task { @MainActor in
                let heard = await Self.transcribe(url)
                self.transcribing = false
                // The runner may have timed out and cleaned up meanwhile: only the request still waiting, with Eye on.
                guard self.timer != nil, Self.safeFile(file), let again = try? Data(contentsOf: file),
                      Self.request(again)?.id == request.id else { return }
                guard let heard, !heard.isEmpty, let id = self.submit(heard, true) else {
                    return self.write(["id": request.id, "status": "failed", "error": "nothing heard"], to: folder)
                }
                self.pending = (request, id)
            }
        }
    }

    private func write(_ result: [String: Any], to folder: URL) {
        guard let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) else { return }
        let temporary = folder.appendingPathComponent(".result-\(UUID().uuidString).json")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if rename(temporary.path, folder.appendingPathComponent("result.json").path) != 0 { try? FileManager.default.removeItem(at: temporary) }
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
