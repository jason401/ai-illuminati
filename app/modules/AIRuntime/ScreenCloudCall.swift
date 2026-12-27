import Foundation
import AIModels
import AIAccounts

/// B2: An inference caller for one picked cloud model. `warm` may start the next call's process ahead (B3: Claude keeps one
/// spare `claude` waiting for its message; others do nothing); `send` is one stateless screen decision as `screenCall`
/// (the last image is the current screen, `event` gets launch/first/result/exit); `cancel` ends a spare and a running
/// call. A caller is for one model and one set of run conditions: The client asks for a new one when either changes and
/// cancels the old one. The caller still selects no account and decides no permission.
public protocol ScreenCloudCall: AnyObject, Sendable {
    var ref: ModelRef { get }
    func warm()
    func send(prompt: String, images: [Data], timeout: TimeInterval, cancel: RunCancellation,
              event: @escaping (String) -> Void, onText: ((String) -> Void)?) throws -> Result<String, ModelFailure>
    func cancel()
}

extension ModelHub {
    /// One stateless screen decision. The caller still selects the account and obtains consent.
    /// The CLI sees only temporary 0600 files. The last image is always the current screen.
    public static func screenCall(_ ref: ModelRef, prompt: String, images: [Data], run: RunConditions,
                                  timeout: TimeInterval, cancel: RunCancellation,
                                  event: @escaping (String) -> Void, onText: ((String) -> Void)?) throws -> Result<String, ModelFailure> {
        precondition((1...3).contains(images.count))
        var conditions = run.usageKind == nil ? run.tagged("screen") : run
        conditions.screenEvent = event
        func send(_ urls: [URL]) throws -> Result<String, ModelFailure> {
            if urls.count < images.count {
                return try withTemporaryImage(images[urls.count]) { try send(urls + [$0]) }
            }
            var request = ModelRequest(prompt: prompt, images: urls, timeout: timeout, run: conditions, ephemeral: true)
            // Keep the one-shot marker internal to the screen path. Ordinary chat may also be unlogged.
            request.run.screenEphemeral = request.ephemeral
            guard let onText else { return ask(ref, request, cancel: cancel) }
            return stream(ref, request, cancel: cancel) { text in
                if !text.isEmpty { event("first") }
                onText(text)
            }
        }
        return try send([])
    }

    /// B2: the caller for `ref` under `run` (server-supplied run conditions).
    public static func screenCaller(_ ref: ModelRef, run: RunConditions) -> any ScreenCloudCall {
        if case .cloud(let id, _, _) = ref, account(id)?.provider.traits.toolRules == .flags {
            return ClaudeScreenCall(ref: ref, run: run)
        }
        return PlainScreenCall(ref: ref, run: run)
    }
}

/// Other providers: each `send` is `screenCall`, `warm` and `cancel` do nothing
/// (a running call ends through its RunCancellation).
final class PlainScreenCall: ScreenCloudCall, @unchecked Sendable {
    let ref: ModelRef
    let run: RunConditions
    init(ref: ModelRef, run: RunConditions) { self.ref = ref; self.run = run }
    func warm() {}
    func send(prompt: String, images: [Data], timeout: TimeInterval, cancel: RunCancellation,
              event: @escaping (String) -> Void, onText: ((String) -> Void)?) throws -> Result<String, ModelFailure> {
        try ModelHub.screenCall(ref, prompt: prompt, images: images, run: run, timeout: timeout, cancel: cancel,
                                event: event, onText: onText)
    }
    func cancel() {}
}

/// The prepared process has no prompt or image. Ownership moves from the slot to just one send.
final class ClaudeSpare {
    let process: Process
    let input = Pipe(), out = Pipe(), err = Pipe()
    let completion = DispatchGroup()
    let started = Date()
    private let group: Bool
    private(set) var writeFailed = false

    init?(_ process: Process, group: Bool) {
        self.process = process
        self.group = group
        process.standardInput = input
        process.standardOutput = out
        process.standardError = err
        guard Self.start(process, completion: completion) else { return nil }
    }

    // Register before launch, even for a spare that could die before checkout. The same group
    // also tracks pipe I/O once a send takes ownership. EOF and process exit can arrive in either order.
    static func start(_ process: Process, completion: DispatchGroup) -> Bool {
        completion.enter()
        process.terminationHandler = { _ in completion.leave() }
        do { try process.run(); return true }
        catch { process.terminationHandler = nil; completion.leave(); return false }
    }

    var fresh: Bool { process.isRunning && Date().timeIntervalSince(started) < 600 }

    // Compare the fully resolved invocation, including settings, wrapper, account folder and guard environment.
    func matches(_ other: Process, group: Bool) -> Bool {
        fresh && self.group == group && process.executableURL == other.executableURL &&
            process.arguments == other.arguments && process.environment == other.environment &&
            process.currentDirectoryURL == other.currentDirectoryURL
    }

    // The line ends with the only newline. A failed write cannot have delivered a complete message.
    func write(_ data: Data) {
        let writer = input.fileHandleForWriting
        defer { try? writer.close() }
        do { try writer.write(contentsOf: data) } catch { writeFailed = true }
    }

    func discard() {
        try? input.fileHandleForWriting.close()
        DispatchQueue.global().async { [process] in RunCancellation.end(process) }
        completion.notify(queue: .global()) { [process, group] in
            if group { kill(-process.processIdentifier, SIGKILL) }
        }
    }
}

final class ClaudeScreenCall: ScreenCloudCall, @unchecked Sendable {
    let ref: ModelRef
    private let run: RunConditions
    private let lock = NSLock()
    private var spare: ClaudeSpare?
    private var preparing = false
    private var cancelled = false
    private var active: [RunCancellation] = []
    /// Tests hold the preparing thread here, right after the spare became available.
    static var publishedForTests: ((Int32) -> Void)?

    init(ref: ModelRef, run: RunConditions) { self.ref = ref; self.run = run }
    deinit { cancel() }

    func warm() {
        guard run.folders == nil, run.screenTools == nil, run.permission == nil, run.steering == nil,
              Answerer.launchForTests == nil else { return }
        let tool = Answerer.toolForTests
        lock.lock()
        guard !cancelled, !preparing, spare?.fresh != true else { lock.unlock(); return }
        let old = spare
        spare = nil
        preparing = true
        lock.unlock()
        old?.discard()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.prepare(tool: tool)
        }
    }

    private func prepare(tool: String?) {
        let next = makeSpare(tool: tool)
        // A send can check out the spare immediately. Its refill must see the slot as available.
        lock.lock()
        preparing = false
        let keep = !cancelled
        if keep { spare = next }
        lock.unlock()
        guard let next else { return }
        if !keep { next.discard(); return }
        Self.publishedForTests?(next.process.processIdentifier)
        DispatchQueue.global().asyncAfter(deadline: .now() + 600) { [weak self, weak next] in
            guard let self, let next else { return }
            self.lock.lock()
            let idle = self.spare === next
            if idle { self.spare = nil }
            self.lock.unlock()
            if idle { next.discard() }
        }
    }

    private func makeSpare(tool: String?) -> ClaudeSpare? {
        guard !lock.withLock({ cancelled }), case .cloud(let id, let model, let effort) = ref,
              let account = ModelHub.account(id), account.provider.traits.toolRules == .flags, !account.isSchool else { return nil }
        var conditions = (run.usageKind == nil ? run.tagged("screen") : run).picking(model: model, effort: effort)
        // Take the ordinary launch path up to process.run(), with no screen data and no usage record.
        var next: ClaudeSpare?
        conditions.prepareScreen = { [weak self] process in
            guard let self, !self.lock.withLock({ self.cancelled }) else { return }
            next = ClaudeSpare(process, group: self.run.processGroup)
        }
        conditions.screenTool = tool
        _ = Answerer.stream(account, prompt: "", run: conditions) { _ in }
        return next
    }

    func send(prompt: String, images: [Data], timeout: TimeInterval, cancel: RunCancellation,
              event: @escaping (String) -> Void, onText: ((String) -> Void)?) throws -> Result<String, ModelFailure> {
        let token = cancel.child()
        let ready = lock.withLock { active.append(token); return spare?.fresh == true }
        defer {
            lock.withLock { active.removeAll { $0 === token } }
            warm()
        }
        var conditions = run
        conditions.takeScreenSpare = { [weak self] in
            guard let self else { return nil }
            return self.lock.withLock { let next = self.spare; self.spare = nil; return next }
        }
        // A check can consume the step's stream without displaying deltas. Cold checks keep their plain flags.
        let sink: ((String) -> Void)? = ready && onText == nil ? { _ in } : onText
        return try ModelHub.screenCall(ref, prompt: prompt, images: images, run: conditions, timeout: timeout,
                                       cancel: token, event: event, onText: sink)
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let old = spare, tokens = active
        spare = nil
        lock.unlock()
        old?.discard()
        tokens.forEach { $0.cancel() }
    }
}

/// Only the stdout reader publishes a result. The caller can also wake on EOF (a failed CLI with no result).
final class ClaudeScreenResult {
    let ready = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var value: Data?
    var output: Data? { lock.withLock { value } }
    func finish(_ data: Data) {
        lock.withLock { value = data }
        ready.signal()
    }
}
