import Foundation

/// 7/9: one cloud call as the goal loop uses it (EyeRun.loop): the lines come while the model writes on
/// (EyeRunHost.decideCloud), so the first runs before the answer ends and the later ones join the queue (6/9) as they
/// come. testEyeCloudCLI's testEyeStreaming drives it, and `nextLine`, through the fake CLI.
@MainActor final class EyeCloudCall {
    enum Arrival {
        case lines([EyeAnswer])
        case over                    // the call ended and gave every line it had
        case failed(EyeFailure)      // it ended with no line at all
        case cancelled
        case stopped                 // the caller's `stop` came true before a line did
    }
    /// What comes before the next line (`nextLine`).
    enum Next { case line(EyeAnswer), none, dropped }
    let started = Date()
    /// When its first action began (ms after `started`), once (eye.jsonl's callTTFAMS).
    var firstActionMS: Int?
    private var waiting: [EyeAnswer] = []
    private var count = 0                        // lines come so far
    private var ended: Arrival?
    private var reader: Task<Void, Never>?

    init(_ events: AsyncStream<EyeCloudEvent>) {
        reader = Task { @MainActor [weak self] in
            for await event in events { self?.take(event) }
            self?.close(.cancelled)              // a stream that stopped without its end
        }
    }
    /// Still writing (`cancelCloud` would stop it).
    var running: Bool { ended == nil }
    /// A line may still come: one waits here, or the call still writes.
    var more: Bool { running || !waiting.isEmpty }

    /// The lines that came and were not taken yet; when none, the next ones or how the call ended. `stop` is asked every
    /// 50 ms while it waits.
    func next(stop: () -> Bool = { false }) async -> Arrival {
        while waiting.isEmpty && ended == nil && !Task.isCancelled {
            if stop() { return .stopped }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        if !waiting.isEmpty { defer { waiting = [] }; return .lines(waiting) }
        return ended ?? .cancelled
    }

    /// After a line ran, before the next (6/9): the next line while the screen did only what the line before expected
    /// (`fits`, asked before waiting and while waiting for a line still being written); else the rest is dropped (the
    /// model reads why) and the call stopped at once (`cancel`, the App's cancelCloud). `none`: the call had no more.
    func nextLine(_ tally: inout EyeGoalState, fits: () -> Bool, cancel: () -> Void) async -> Next {
        if tally.queue.isEmpty, more, case .lines(let lines) = await next(stop: { !fits() }) { tally.add(lines) }
        guard !tally.queue.isEmpty || more else { return .none }
        if fits(), let line = tally.queued() { return .line(line) }
        tally.drop()
        if running { cancel() }
        return .dropped
    }

    private func take(_ event: EyeCloudEvent) {
        switch event {
        case .lines(let lines):
            waiting += lines; count += lines.count
        case .end(.success(let all)):
            waiting += all.dropFirst(count); count = max(count, all.count)
            close(.over)
        case .end(.failure(let f)):
            close(count == 0 ? .failed(f) : .over)   // lines already given stay good: the loop checks each as usual
        case .end(nil):
            close(.cancelled)
        }
    }
    private func close(_ how: Arrival) { if ended == nil { ended = how } }
}
