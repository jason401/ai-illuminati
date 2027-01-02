import Foundation
import AIProjects

// What the app shows of one copy it merges into main by itself (CopyAutoMerge): a phase, the test's stage and current test,
// against the times of past runs. Memory only. Main thread, except MergeLog. Nothing here reaches the sidebar: OpenRooms.Shown
// holds only the counts, so stage and log ticks redraw no row (a view reads the job itself, with its own timer).
final class MergeProgress: ObservableObject, Identifiable {
    enum Phase: Equatable {
        case queued(position: Int), checking, takingMain, testing, merging, sentBack, done, held
        var isQueuedPhase: Bool { if case .queued = self { return true }; return false }
    }
    struct Stage: Equatable { var n: Int, total: Int, name: String }
    // What CopyAutoMerge.steps reports, from its queue. waiting: what it waits for now without a card (a busy main folder), nil: no longer.
    enum Update: Equatable { case phase(Phase), test(CopyTestEvent), waiting(String?) }

    let path: String, project: String, source: CopyAutoMerge.Source, queuedAt: Date
    var id: String { path }
    @Published private(set) var phase: Phase
    @Published private(set) var stage: Stage?
    @Published private(set) var current: String?
    @Published private(set) var waiting: String?   // "Will merge when main is free": the app waits, no user card (gone at the next phase)
    private(set) var phaseStarted: Date, testStarted: Date?, stageStarted: Date?
    let estimate: RunTimings.Estimate?
    let log = MergeLog()

    init(path: String, project: String, source: CopyAutoMerge.Source, phase: Phase, estimate: RunTimings.Estimate?, now: Date = Date()) {
        self.path = path; self.project = project; self.source = source; self.phase = phase; self.estimate = estimate
        queuedAt = now; phaseStarted = now
    }
    var coordinator: UUID? { if case .order(let coordinator, _, _) = source { return coordinator }; return nil }
    var isQueued: Bool { phase.isQueuedPhase }

    func set(_ next: Phase, now: Date = Date()) {
        guard next != phase else { return }
        if !(isQueued && next.isQueuedPhase) { phaseStarted = now; waiting = nil }   // a place moving up in line is the same wait
        phase = next
        if next == .testing, testStarted == nil { testStarted = now }
    }
    // A test event's state (main thread). Its text goes to the log with `feed`.
    func apply(_ event: CopyTestEvent, now: Date = Date()) {
        switch event {
        case .stage(let n, let total, let name): stage = Stage(n: n, total: total, name: name); stageStarted = now; current = nil
        case .current(let test): current = test
        case .line: break
        }
    }
    func apply(_ update: Update, now: Date = Date()) {
        switch update {
        case .phase(let next): set(next, now: now)
        case .test(let event): apply(event, now: now)
        case .waiting(let text): waiting = text; if let text { log.append(text) }
        }
    }
    // A test line from any thread: its text is logged at once, a stage or current test changes the state on the main queue.
    func feed(_ event: CopyTestEvent) {
        switch event {
        case .stage(let n, let total, let name): log.append("[\(n)/\(total)] \(name)")
        case .current(let test): log.append("▶ " + test)
        case .line(let text): log.append(text); return
        }
        DispatchQueue.main.async { [weak self] in self?.apply(event) }
    }

    // MARK: Progress and time left

    // How far the test is (0...0.99) and the seconds left, from the estimate's stage medians: the finished stages, and the
    // current one by its time so far; an overrunning stage stops at 99% of itself, so the bar never shows done before the test is
    // and the time left is never negative. nil: no estimate (the bar is indeterminate) or not testing.
    struct Forecast: Equatable { var fraction: Double, remaining: TimeInterval, overdue: Bool }
    func forecast(now: Date = Date()) -> Forecast? {
        guard phase == .testing, let estimate, let started = testStarted else { return nil }
        return Self.forecast(estimate, stage: stage, stageElapsed: stageStarted.map { now.timeIntervalSince($0) }, testElapsed: now.timeIntervalSince(started))
    }
    static func forecast(_ estimate: RunTimings.Estimate, stage: Stage?, stageElapsed: TimeInterval?, testElapsed: TimeInterval) -> Forecast? {
        let medians = estimate.stages.map { max(0, $0.seconds) }, total = medians.reduce(0, +)
        guard total > 0, testElapsed.isFinite else { return nil }
        if let stage, stage.total == medians.count, (1...stage.total).contains(stage.n), let stageElapsed, medians[stage.n - 1] > 0 {
            let done = medians[..<(stage.n - 1)].reduce(0, +), size = medians[stage.n - 1]
            let part = min(max(0, stageElapsed) / size, 0.99)
            let at = done + part * size
            return Forecast(fraction: min(at / total, 0.99), remaining: max(0, total - at), overdue: stageElapsed > size)
        }
        // No usable stage yet: the whole test against its median.
        let elapsed = max(0, testElapsed), part = min(elapsed / total, 0.99)
        return Forecast(fraction: part, remaining: max(0, total - part * total), overdue: elapsed > total)
    }
}

// A copy's output lines for the log view: the last 200 lines of 300 characters, kept under a lock so the output pipes' threads
// add to it directly. Nothing is published per line: `revision` goes up, at most every 0.5 s, only while a view is attached.
final class MergeLog: ObservableObject {
    static let maxLines = 200, maxChars = 300, interval: TimeInterval = 0.5
    @Published private(set) var revision = 0
    private let lock = NSLock()
    private var lines: [String] = [], dirty = false, viewers = 0
    private var timer: DispatchSourceTimer?

    // Text as shown: ANSI codes out, the home folder as ~, cut at 300 characters. nil: empty.
    static func clean(_ raw: String) -> String? {
        var text = raw.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
        let home = NSHomeDirectory()
        if home.count > 1 { text = text.replacingOccurrences(of: home, with: "~") }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(maxChars))
    }
    // Any thread. A text with line breaks is several lines.
    func append(_ text: String) {
        let add = text.split(whereSeparator: \.isNewline).compactMap { Self.clean(String($0)) }
        guard !add.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        lines.append(contentsOf: add)
        if lines.count > Self.maxLines { lines.removeFirst(lines.count - Self.maxLines) }
        dirty = true
    }
    var tail: [String] { lock.lock(); defer { lock.unlock() }; return lines }
    var isTicking: Bool { lock.lock(); defer { lock.unlock() }; return timer != nil }

    // A view showing the log: the timer runs only between attach and detach (main thread).
    func attach() {
        lock.lock(); defer { lock.unlock() }
        viewers += 1
        guard timer == nil else { return }
        dirty = true   // the first tick shows what is there
        let next = DispatchSource.makeTimerSource(queue: .main)
        next.schedule(deadline: .now() + Self.interval, repeating: Self.interval)
        next.setEventHandler { [weak self] in self?.tick() }
        timer = next
        next.resume()
    }
    func detach() {
        lock.lock(); defer { lock.unlock() }
        viewers = max(0, viewers - 1)
        guard viewers == 0, let stopped = timer else { return }
        timer = nil
        stopped.setEventHandler {}
        stopped.cancel()
    }
    private func tick() {
        lock.lock()
        let bump = dirty && timer != nil
        if bump { dirty = false }
        lock.unlock()
        if bump { revision += 1 }
    }
    deinit { timer?.cancel() }
}
