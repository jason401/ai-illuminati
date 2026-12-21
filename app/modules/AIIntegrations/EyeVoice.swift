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

    /// W6 TTS barge-in / echo policy (pure, tested):
    /// - When AEC is active on the shared AVAudioEngine, any incoming speech stops TTS (<0.3 s) and proceeds.
    /// - When AEC is unavailable (some Bluetooth headsets), incoming speech while TTS plays is dropped to prevent echo commands.
    public enum BargeIn: Equatable { case stopTTSAndListen, dropWhileSpeaking, normal }

    public static func bargeInAction(speaking: Bool, aecActive: Bool, text: String) -> BargeIn {
        guard speaking else { return .normal }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .normal }
        return aecActive ? .stopTTSAndListen : .dropWhileSpeaking
    }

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

    /// Adaptive end-of-utterance silence threshold (W7): avoids cutting Korean mid-sentence pauses while staying fast
    /// on completed requests.
    /// - Completed ending (줘/해/봐/요/라/자/./?/! or complete English verb): 0.45 s
    /// - Connecting ending (고/해서/하고/그리고/다음에/면서/and/then): 1.0 s
    /// - Otherwise: 0.8 s
    public static func pauseDuration(for text: String) -> TimeInterval {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0.8 }
        let lower = trimmed.lowercased()
        let noPunct = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ","))
        let lastWord = lower.split(whereSeparator: \.isWhitespace).last.map { String($0).trimmingCharacters(in: .punctuationCharacters) } ?? ""
        let connectingWords: Set<String> = ["그리고", "그다음", "그다음에", "다음에", "그리고나서", "그러고", "and", "then", "after", "or"]
        if connectingWords.contains(lastWord) { return 1.0 }
        let connectingSuffixes = ["열고", "켜고", "띄우고", "들어가고", "가고", "검색하고", "찾고", "누르고", "클릭하고", "쓰고", "입력하고", "치고",
                                  "닫고", "내리고", "올리고", "선택하고", "복사하고", "붙여넣고", "저장하고", "실행하고",
                                  "열어서", "켜서", "띄워서", "들어가서", "가서", "검색해서", "찾아서", "눌러서", "클릭해서", "선택해서",
                                  "복사해서", "실행해서", "이동해서", "이동하고", "접속해서", "접속하고", "하고", "해서", "면서", "말고"]
        if connectingSuffixes.contains(where: { noPunct.hasSuffix($0) }) { return 1.0 }
        if [".", "?", "!"].contains(where: { trimmed.hasSuffix($0) }) { return 0.45 }
        let doneSuffixes = ["줘", "해", "봐", "요", "라", "자", "까", "어", "야", "지", "닫아", "내려", "올려", "켜", "꺼", "써", "쳐", "눌러", "열어", "지워", "멈춰"]
        if doneSuffixes.contains(where: { noPunct.hasSuffix($0) }) { return 0.45 }
        let englishLeads = ["open ", "launch ", "switch to ", "go to ", "scroll ", "click ", "press ", "type ", "search ", "close ", "new tab", "refresh", "reload", "undo", "copy", "paste", "save"]
        if englishLeads.contains(where: { lower.hasPrefix($0) || lower == $0 }) && !connectingWords.contains(lastWord) { return 0.45 }
        return 0.8
    }

    /// W7 early start: extracts a reversible, unambiguous, non-negated action from a finalized connecting clause while
    /// the speaker is still finishing the sentence. Only app open/switch and scroll may run early.
    public static func earlyAction(clause: String, isApp: (String) -> Bool) -> EyeIntent? {
        let trimmed = clause.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\""), !trimmed.contains("'"), !trimmed.contains("“"), !trimmed.contains("‘") else { return nil }
        let lower = trimmed.lowercased()
        if ["말고", "지마", "지 마", "안 ", "don't", "dont", "never", "not "].contains(where: { lower.contains($0) }) { return nil }
        let parts = EyeIntents.parse(trimmed, isApp: isApp)
        guard let first = parts.first else { return nil }
        switch first.intent {
        case .open, .switchTo, .scroll: return first.intent
        default: return nil
        }
    }

    /// The transcriber's pieces joined into one sentence: tracks turnID, adaptive pause (0.45 / 0.8 / 1.0 s) counted
    /// from the last text change (not finalization arrival), early finalized connecting clauses, and stall detection.
    struct Phrase {
        static let pause: TimeInterval = 0.8
        /// Words heard but never finished for this long: the panel asks to say it again.
        static let stall: TimeInterval = 5
        private(set) var turnID = UUID()
        private(set) var pending = ""
        private(set) var volatile = ""
        private(set) var emittedClauses: [String] = []
        private var lastHeard = Date.distantPast
        private var lastTextChange = Date.distantPast
        /// What the panel shows in gray.
        var shown: String { [pending, volatile].filter { !$0.isEmpty }.joined(separator: " ") }
        var currentPause: TimeInterval { EyeSpeech.pauseDuration(for: pending.isEmpty ? volatile : shown) }

        /// `.stop` at once for a stop word said alone, else nil (the sentence comes from `take`).
        /// Also returns a newly finalized connecting clause (deduplicated per turn) in `earlyClause` when available.
        mutating func heard(_ text: String, final: Bool, at now: Date, earlyClause: inout String?) -> Heard? {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let beforeShown = shown
            if beforeShown.isEmpty && !text.isEmpty {
                turnID = UUID()
                emittedClauses = []
            }
            lastHeard = now
            if !final {
                if text != volatile { volatile = text; lastTextChange = now }
                return nil
            }
            volatile = ""
            if pending.isEmpty, EyeSpeech.heard(text) == .stop {
                clear()
                return .stop
            }
            if !text.isEmpty {
                let nextPending = pending.isEmpty ? text : pending + " " + text
                if nextPending != beforeShown { lastTextChange = now }
                pending = nextPending
                // Check if this finalized piece ended a connecting clause ("사파리 열고", "크롬 열어서", ...).
                let splitClauses = EyeIntents.split(pending)
                if let candidate = splitClauses.first, !emittedClauses.contains(candidate),
                   EyeSpeech.pauseDuration(for: pending) >= 1.0 || splitClauses.count > 1 {
                    emittedClauses.append(candidate)
                    earlyClause = candidate
                }
            }
            return nil
        }

        mutating func heard(_ text: String, final: Bool, at now: Date) -> Heard? {
            var ignored: String? = nil
            return heard(text, final: final, at: now, earlyClause: &ignored)
        }

        /// Remaining delay until `take` should fire, or nil when nothing is pending.
        func remainingPause(now: Date) -> TimeInterval? {
            guard !pending.isEmpty, volatile.isEmpty else { return nil }
            let elapsed = now.timeIntervalSince(lastTextChange)
            return max(0, EyeSpeech.pauseDuration(for: pending) - elapsed)
        }

        /// The finished sentence once the speaker has paused for `pauseDuration(for: pending)`, else nil.
        mutating func take(now: Date) -> Heard? {
            let need = EyeSpeech.pauseDuration(for: pending)
            guard !pending.isEmpty, volatile.isEmpty, now.timeIntervalSince(lastTextChange) >= need else { return nil }
            defer { clear() }
            return EyeSpeech.heard(pending)
        }

        /// What was heard when the transcriber stopped mid-sentence for `stall`, once; else nil.
        mutating func stalled(now: Date) -> Heard? {
            guard !volatile.isEmpty, now.timeIntervalSince(lastHeard) >= Self.stall else { return nil }
            defer { clear() }
            return .unclear(shown)
        }

        mutating func clear() { pending = ""; volatile = ""; emittedClauses = []; turnID = UUID() }
    }
}

/// The microphone and the transcriber; `start` once the panel shows with Eye on, `stop` when either goes.
@available(macOS 26.0, *)
@MainActor public final class EyeVoice {
    /// What is being heard (gray in the panel); "" when nothing.
    public var hearing: ((String) -> Void)?
    /// A finished sentence or a stop word, with its turn ID.
    public var heard: ((EyeSpeech.Heard) -> Void)?
    /// W7: a finalized connecting clause emitted mid-utterance with the current turn ID for early reversible start.
    public var clause: ((UUID, String) -> Void)?
    /// W7: fired briefly after volatile text pauses (~0.2 s) so the app may run a speculative decide on clean checkpoint C.
    public var paused: ((UUID, String) -> Void)?
    /// A step while starting (the first download of the Korean transcriber).
    public var said: ((String) -> Void)?
    /// Why listening stopped by itself: no permission, no transcriber, the microphone went away.
    public var failed: ((String) -> Void)?
    /// Current utterance's turn ID.
    public var currentTurnID: UUID { phrase.turnID }
    /// Visible UI labels supplied as context words for hearing correction and transcriber hints (W10).
    public private(set) var contextWords: [String] = []
    public func setContextWords(_ words: [String]) { contextWords = Array(words.prefix(40)) }
    /// W6: whether on-device TTS is currently speaking and whether Voice Processing AEC is active on this audio device.
    public private(set) var isSpeaking = false
    public private(set) var aecActive = false
    private(set) var listening = false

    private var generation = 0
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var synthesizer: AVSpeechSynthesizer?
    private var ttsID = 0
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var tasks: [Task<Void, Never>] = []
    private var pauseTimer: Task<Void, Never>?
    private var stallTimer: Task<Void, Never>?
    private var specTimer: Task<Void, Never>?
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
            let engine = AVAudioEngine()
            let node = engine.inputNode
            // W6: enable Voice Processing AEC so TTS played through this same engine is cancelled from the mic.
            do {
                try node.setVoiceProcessingEnabled(true)
                aecActive = node.isVoiceProcessingEnabled
            } catch {
                aecActive = false
            }
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: nil)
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
            self.player = player
        } catch {
            guard live else { return }
            fail((error as? Why)?.text ?? error.localizedDescription)
        }
    }

    public func stop() {
        generation += 1
        listening = false
        stopSpeaking()
        pauseTimer?.cancel(); pauseTimer = nil
        stallTimer?.cancel(); stallTimer = nil
        specTimer?.cancel(); specTimer = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        player = nil
        aecActive = false
        input?.finish()
        input = nil
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
        tasks.forEach { $0.cancel() }
        tasks = []
        phrase.clear()
        hearing?("")
    }

    /// W6: speaks an answer through the shared voice-processing AVAudioEngine (write(_:toBufferCallback:) -> player node)
    /// so macOS AEC cancels it from the mic and user speech barges in within < 0.3 s.
    public func speak(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        stopSpeaking()
        ttsID += 1
        let myID = ttsID
        isSpeaking = true
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: trimmed.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } ? "ko-KR" : "en-US")
        let synth = AVSpeechSynthesizer()
        synthesizer = synth
        if let engine, player != nil, engine.isRunning {
            let outFormat = engine.mainMixerNode.outputFormat(forBus: 0)
            var pendingBuffers = 0
            var writeEnded = false
            synth.write(utterance) { [weak self] buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.ttsID == myID, let player = self.player else { return }
                    if pcm.frameLength == 0 {
                        writeEnded = true
                        if pendingBuffers == 0 { self.isSpeaking = false }
                        return
                    }
                    let playBuf: AVAudioPCMBuffer
                    if pcm.format == outFormat {
                        playBuf = pcm
                    } else if let conv = AVAudioConverter(from: pcm.format, to: outFormat),
                              let converted = Self.convert(pcm, conv, to: outFormat) {
                        playBuf = converted
                    } else {
                        return
                    }
                    pendingBuffers += 1
                    if !player.isPlaying { player.play() }
                    player.scheduleBuffer(playBuf) {
                        Task { @MainActor [weak self] in
                            guard let self, self.ttsID == myID else { return }
                            pendingBuffers = max(0, pendingBuffers - 1)
                            if writeEnded && pendingBuffers == 0 { self.isSpeaking = false }
                        }
                    }
                }
            }
        } else {
            // Listening engine is off (e.g. muted): fall back to direct AVSpeechSynthesizer.
            synth.speak(utterance)
            Task { [weak self] in
                while synth.isSpeaking { try? await Task.sleep(nanoseconds: 150_000_000) }
                if let self, self.ttsID == myID { self.isSpeaking = false }
            }
        }
    }

    public func stopSpeaking() {
        ttsID += 1
        isSpeaking = false
        player?.stop()
        synthesizer?.stopSpeaking(at: .immediate)
        synthesizer = nil
    }

    private func take(_ text: String, final: Bool) {
        switch EyeSpeech.bargeInAction(speaking: isSpeaking, aecActive: aecActive, text: text) {
        case .dropWhileSpeaking:
            return
        case .stopTTSAndListen:
            stopSpeaking()
        case .normal:
            break
        }
        let now = Date()
        var early: String? = nil
        let stop = phrase.heard(text, final: final, at: now, earlyClause: &early)
        let tid = phrase.turnID
        let shown = phrase.shown
        hearing?(shown)
        if let stop {
            pauseTimer?.cancel(); stallTimer?.cancel(); specTimer?.cancel()
            heard?(stop)
            return
        }
        if let early { clause?(tid, early) }
        rescheduleTimers(mine: generation, turnID: tid, shown: shown, now: now)
    }

    // W7: exact cancellable timers replacing the 200 ms polling loop.
    private func rescheduleTimers(mine: Int, turnID: UUID, shown: String, now: Date) {
        pauseTimer?.cancel(); pauseTimer = nil
        stallTimer?.cancel(); stallTimer = nil
        specTimer?.cancel(); specTimer = nil

        if let wait = phrase.remainingPause(now: now) {
            pauseTimer = Task { [weak self] in
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                guard !Task.isCancelled, let self, self.generation == mine else { return }
                if let done = self.phrase.take(now: Date()) {
                    self.hearing?(self.phrase.shown)
                    self.heard?(done)
                }
            }
        }
        if !phrase.volatile.isEmpty {
            let stallDelay = EyeSpeech.Phrase.stall
            stallTimer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(stallDelay * 1_000_000_000))
                guard !Task.isCancelled, let self, self.generation == mine else { return }
                if let stalled = self.phrase.stalled(now: Date()) {
                    self.hearing?(self.phrase.shown)
                    self.heard?(stalled)
                }
            }
        }
        if !shown.isEmpty {
            specTimer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled, let self, self.generation == mine, self.phrase.shown == shown else { return }
                self.paused?(turnID, shown)
            }
        }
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
