import AVFoundation
import Speech
import AILocalization

// Eye of Providence's ears, the way Skydive listens: while the panel is up and Eye is on (and not muted) the microphone
// stays open and Apple's on-device transcriber (SpeechAnalyzer, macOS 26+) writes down what is said; nothing leaves the
// Mac and nothing is saved. What is being heard is only shown; a goal is a finished sentence, after the speaker pauses.
// A small model cannot tell a half sentence from a whole one, so it never starts on a part (Skydive's big model does).
//
// `EyeSpeech` is the pure part (which words stop, when a sentence is finished), tested in mode2 testEye.
public enum EyeSpeech {
    /// reply: a short yes or no ("응", "네", "ok"), an answer only when Eye has just asked. unclear: the transcriber stalled
    /// mid-sentence; the panel says so instead of staying silent.
    public enum Heard: Equatable { case stop, goal(String), reply(String), unclear(String), nothing }

    // A whole sentence of only these stops at once and never reaches the model; "음악 멈춰" is a goal.
    static let stopWords: Set<String> = ["멈춰", "멈춰요", "멈춰줘", "멈춰봐", "그만", "그만해", "그만해요", "그만해줘", "정지", "스톱", "stop", "stopit", "stopnow"]

    static let replies: Set<String> = ["응", "어응", "네", "예", "넵", "넹", "ㅇㅇ", "그래", "맞아", "아니", "아니요", "아니오", "아뇨",
                                       "ok", "okay", "yes", "yeah", "yep", "no", "nope"]

    public static func heard(_ text: String) -> Heard {
        let trimmed = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        let key = String(trimmed.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation })
        if stopWords.contains(key) { return .stop }
        if replies.contains(key) { return .reply(trimmed) }
        return key.count < 2 ? .nothing : .goal(trimmed)   // "음", "어", a cough
    }

    /// The transcriber's pieces joined into one sentence: final pieces wait until the speaker has paused for `pause`
    /// with nothing new being heard; a stop word alone stops at once.
    struct Phrase {
        static let pause: TimeInterval = 0.8
        /// Words heard but never finished for this long: the panel asks to say it again.
        static let stall: TimeInterval = 5
        private(set) var pending = ""
        private(set) var volatile = ""
        private var lastHeard = Date.distantPast
        /// What the panel shows in gray.
        var shown: String { [pending, volatile].filter { !$0.isEmpty }.joined(separator: " ") }

        /// `.stop` at once for a stop word said alone, else nil (the sentence comes from `take`).
        mutating func heard(_ text: String, final: Bool, at now: Date) -> Heard? {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            lastHeard = now
            guard final else { volatile = text; return nil }
            volatile = ""
            if pending.isEmpty, EyeSpeech.heard(text) == .stop { return .stop }
            if !text.isEmpty { pending = pending.isEmpty ? text : pending + " " + text }
            return nil
        }

        /// The finished sentence once the speaker has paused, else nil.
        mutating func take(now: Date) -> Heard? {
            guard !pending.isEmpty, volatile.isEmpty, now.timeIntervalSince(lastHeard) >= Self.pause else { return nil }
            defer { pending = "" }
            return EyeSpeech.heard(pending)
        }

        /// What was heard when the transcriber stopped mid-sentence for `stall`, once; else nil.
        mutating func stalled(now: Date) -> Heard? {
            guard !volatile.isEmpty, now.timeIntervalSince(lastHeard) >= Self.stall else { return nil }
            defer { clear() }
            return .unclear(shown)
        }

        mutating func clear() { pending = ""; volatile = "" }
    }
}

/// The microphone and the transcriber; `start` once the panel shows with Eye on, `stop` when either goes.
@available(macOS 26.0, *)
@MainActor public final class EyeVoice {
    /// What is being heard (gray in the panel); "" when nothing.
    public var hearing: ((String) -> Void)?
    /// A finished sentence or a stop word.
    public var heard: ((EyeSpeech.Heard) -> Void)?
    /// A step while starting (the first download of the Korean transcriber).
    public var said: ((String) -> Void)?
    /// Why listening stopped by itself: no permission, no transcriber, the microphone went away.
    public var failed: ((String) -> Void)?
    private(set) var listening = false

    private var generation = 0
    private var engine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var tasks: [Task<Void, Never>] = []
    private var phrase = EyeSpeech.Phrase()

    public init() {}

    public func start() async {
        guard !listening else { return }
        generation += 1
        let mine = generation
        listening = true
        var live: Bool { generation == mine }
        do {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: break
            case .notDetermined:
                guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Why(Self.noMicrophone) }
            default: throw Why(Self.noMicrophone)
            }
            guard live else { return }
            guard SpeechTranscriber.isAvailable,
                  let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ko-KR")) else {
                throw Why(L("이 Mac에서는 한국어 받아쓰기를 쓸 수 없어요.", "Korean transcription is not available on this Mac."))
            }
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                said?(L("한국어 받아쓰기 파일 받는 중 (처음 한 번)", "Getting Korean transcription (once)"))
                try await request.downloadAndInstall()
            }
            guard live else { return }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                throw Why(L("받아쓰기에 맞는 소리 형식이 없어요.", "No audio format fits the transcriber."))
            }
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            try await analyzer.start(inputSequence: stream)
            guard live else { await analyzer.cancelAndFinishNow(); return }
            self.analyzer = analyzer
            input = continuation
            tasks.append(Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        guard let self, self.generation == mine else { return }
                        self.take(String(result.text.characters), final: result.isFinal)
                    }
                } catch {
                    guard let self, self.generation == mine else { return }
                    self.fail(L("받아쓰기가 멈췄어요: ", "Transcription stopped: ") + error.localizedDescription)
                }
            })
            // Finished sentences come out once the speaker pauses, also when nothing new is heard.
            tasks.append(Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    guard let self, self.generation == mine else { return }
                    if let heard = self.phrase.take(now: Date()) ?? self.phrase.stalled(now: Date()) { self.hearing?(self.phrase.shown); self.heard?(heard) }
                }
            })
            let engine = AVAudioEngine()
            let node = engine.inputNode
            let natural = node.outputFormat(forBus: 0)
            guard natural.sampleRate > 0, let converter = AVAudioConverter(from: natural, to: format) else {
                throw Why(L("마이크를 찾지 못했어요.", "No microphone found."))
            }
            node.installTap(onBus: 0, bufferSize: 4096, format: natural) { buffer, _ in
                if let converted = Self.convert(buffer, converter, to: format) { continuation.yield(AnalyzerInput(buffer: converted)) }
            }
            engine.prepare()
            try engine.start()
            self.engine = engine
        } catch {
            guard live else { return }
            fail((error as? Why)?.text ?? error.localizedDescription)
        }
    }

    public func stop() {
        generation += 1
        listening = false
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        input?.finish()
        input = nil
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
        tasks.forEach { $0.cancel() }
        tasks = []
        phrase.clear()
        hearing?("")
    }

    private func take(_ text: String, final: Bool) {
        let stop = phrase.heard(text, final: final, at: Date())
        hearing?(phrase.shown)
        if let stop { heard?(stop) }
    }

    private func fail(_ why: String) {
        stop()
        failed?(why)
    }

    static let noMicrophone = L("마이크 권한이 없어요. 설정 › 일반 › 권한에서 켜세요.", "No microphone permission. Turn it on in Settings › General › Permissions.")

    private struct Why: Error { let text: String; init(_ text: String) { self.text = text } }

    // The microphone's format (often 48 kHz stereo float) to the transcriber's (16 kHz mono); runs on the audio thread.
    nonisolated static func convert(_ buffer: AVAudioPCMBuffer, _ converter: AVAudioConverter, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 1
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            if given { outStatus.pointee = .noDataNow; return nil }
            given = true
            outStatus.pointee = .haveData
            return buffer
        }
        return status == .error || out.frameLength == 0 ? nil : out
    }
}
