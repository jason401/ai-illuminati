import SwiftUI
import AppKit
import AILocalization

// What the user sees of a copy the app merges by itself (MergeProgress): a card in the coordinator's dock (MergeRow), the
// log's tail (MergeLogView) and one line for a copy's own review card (MergeCompactStatus). Only MergeRow and the compact
// line own a 1 s TimelineView, so neither the dock around them nor the sidebar redraws each second; the log redraws at
// MergeLog's 0.5 s only while it is open.

extension MergeProgress.Phase {
    // The six steps of the timeline, in order; a conflict sent back sits at "latest main", a held copy at the end.
    static let steps: [String] = [L("줄 서는 중", "In line"), L("확인 중", "Checking"), L("최신 main 넣는 중", "Taking main in"),
                                  L("테스트 중", "Testing"), L("합치는 중", "Merging"), L("끝", "Done")]
    var step: Int {
        switch self {
        case .queued: return 0
        case .checking: return 1
        case .takingMain, .sentBack: return 2
        case .testing: return 3
        case .merging: return 4
        case .done, .held: return 5
        }
    }
    var label: String {
        switch self {
        case .sentBack: return L("충돌을 AI에게 보냈어요", "Conflicts sent back to the AI")
        case .held: return L("안 합쳤어요", "Not merged")
        case .done: return L("합쳤어요", "Merged")
        case .queued(let position): return L("줄 서는 중 (\(position)번째)", "In line (#\(position))")
        default: return Self.steps[step]
        }
    }
    var key: String {
        switch self {
        case .queued: return "queued"
        case .checking: return "checking"
        case .takingMain: return "takingMain"
        case .testing: return "testing"
        case .merging: return "merging"
        case .sentBack: return "sentBack"
        case .done: return "done"
        case .held: return "held"
        }
    }
}

extension MergeProgress {
    // Since the test began while it runs (or merges), else since the phase began.
    var startedAt: Date { (phase == .testing || phase == .merging ? testStarted : nil) ?? phaseStarted }
    func elapsed(_ now: Date = Date()) -> TimeInterval { max(0, now.timeIntervalSince(startedAt)) }
    var stageText: String? { stage.map { "[\($0.n)/\($0.total)] \($0.name)" } }

    // "m:ss", or "h:mm:ss".
    static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds)), h = s / 3600, m = s % 3600 / 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s % 60) : String(format: "%d:%02d", m, s % 60)
    }
    static func minutes(_ seconds: TimeInterval) -> String {
        let m = max(1, Int((max(0, seconds) / 60).rounded(.up)))
        return L("약 \(m)분", "about \(m) min")
    }
    // The one line of the phone and the compact status: phase, stage, time so far.
    func line(_ now: Date = Date()) -> String {
        [phase.label, phase == .testing ? stageText : nil, phase.isQueuedPhase ? nil : Self.clock(elapsed(now))].compactMap { $0 }.joined(separator: " · ")
    }
    // The work in line before `job`: what the running one has left, and each queued one ahead by its own p50. nil: nothing known.
    static func wait(before job: MergeProgress, in all: [MergeProgress], now: Date = Date()) -> TimeInterval? {
        guard case .queued(let position) = job.phase else { return nil }
        var total = 0.0, known = false
        for other in all where other.path != job.path {
            if other.isQueued {
                guard case .queued(let place) = other.phase, place < position, let p50 = other.estimate?.p50, p50 > 0 else { continue }
                total += p50; known = true
            } else if let estimate = other.estimate, estimate.p50 > 0 {
                total += other.forecast(now: now)?.remaining ?? estimate.p50; known = true
            }
        }
        return known ? total : nil
    }
}

// Which cards are unfolded and which have their log open (no @State, as OrderDockFold). Kept while the app runs.
final class MergeFold: ObservableObject {
    static let shared = MergeFold()
    @Published private(set) var open: Set<String> = []
    @Published private(set) var logs: Set<String> = []
    func toggle(_ path: String) { if open.contains(path) { open.remove(path) } else { open.insert(path) } }
    func toggleLog(_ path: String) { if logs.contains(path) { logs.remove(path) } else { logs.insert(path) } }
}

// A copy in the dock: one line folded; unfolded, the six steps, the stage, the test last seen, the bar and the log.
struct MergeRow: View {
    @ObservedObject var job: MergeProgress
    let all: [MergeProgress]        // every job in line (for "앞 작업")
    @ObservedObject private var fold = MergeFold.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date, open = fold.open.contains(job.path)
            VStack(alignment: .leading, spacing: 5) {
                Button { withAnimation(.easeInOut(duration: 0.15)) { fold.toggle(job.path) } } label: {
                    HStack(spacing: 6) {
                        Text("⇄").font(.system(size: 12, weight: .semibold)).foregroundStyle(tint)
                        Text(L("자동 merge", "Auto merge")).font(.system(size: 12, weight: .semibold))
                        Text(headline(now)).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 10)).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(open ? L("접기", "Fold") : L("진행 보기", "Show progress"))
                if open { details(now) }
            }
            .font(.system(size: 12)).padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 10)).padding(.bottom, 2)
        }
    }

    private var tint: Color { job.phase == .held || job.phase == .sentBack ? .orange : job.phase == .done ? .green : .blue }

    private func headline(_ now: Date) -> String {
        var parts = [job.phase.label]
        if job.phase == .testing, let stage = job.stageText { parts.append(stage) }
        if !job.isQueued { parts.append(MergeProgress.clock(job.elapsed(now))) }
        if let forecast = job.forecast(now: now), !forecast.overdue { parts.append(MergeProgress.minutes(forecast.remaining) + L(" 남음", " left")) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func details(_ now: Date) -> some View {
        steps
        if let stage = job.stageText, job.phase == .testing { Text(stage).font(.system(size: 11)) }
        if let current = job.current, job.phase == .testing {
            Text(L("마지막으로 본 테스트 (약 1분 간격): ", "Last test seen (about every minute): ") + current)
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(current)
        }
        if job.phase == .testing { bar(now) }
        if case .queued(let position) = job.phase {
            let count = all.filter(\.isQueued).count
            let ahead = MergeProgress.wait(before: job, in: all, now: now).map { L(" · 앞 작업 \(MergeProgress.minutes($0)) 남음", " · \(MergeProgress.minutes($0)) of work ahead") } ?? ""
            Text(L("줄 \(position)/\(count)", "In line \(position)/\(count)") + ahead).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        MergeCompactLogToggle(job: job)
    }

    private var steps: some View {
        let at = job.phase.step
        return HStack(spacing: 3) {
            ForEach(Array(MergeProgress.Phase.steps.enumerated()), id: \.offset) { item in
                VStack(spacing: 2) {
                    Capsule().fill(item.offset < at ? Color.green.opacity(0.7) : item.offset == at ? tint : Color.primary.opacity(0.12)).frame(height: 4)
                    Text(item.element).font(.system(size: 9)).foregroundStyle(item.offset == at ? .primary : .secondary).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
        }
    }

    @ViewBuilder private func bar(_ now: Date) -> some View {
        if let forecast = job.forecast(now: now) {
            ProgressView(value: min(forecast.fraction, 0.99)).controlSize(.small)
                .help(job.estimate.map { L("대부분 \(MergeProgress.minutes($0.p90)) 안에 끝나요 (p90)", "Most runs end within \(MergeProgress.minutes($0.p90)) (p90)") } ?? "")
            Text(forecast.overdue ? L("예상보다 오래 걸려요", "Taking longer than expected")
                 : MergeProgress.minutes(forecast.remaining) + L(" 남음 (p50)", " left (p50)"))
                .font(.system(size: 11)).foregroundStyle(forecast.overdue ? Color.orange : Color.secondary)
        } else {
            ProgressView().progressViewStyle(.linear).controlSize(.small)
            Text(L("처음이라 시간을 몰라요", "First run: no time estimate yet")).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

// The "로그 보기" toggle and, open, the log under it.
struct MergeCompactLogToggle: View {
    let job: MergeProgress
    @ObservedObject private var fold = MergeFold.shared
    var body: some View {
        let open = fold.logs.contains(job.path)
        VStack(alignment: .leading, spacing: 4) {
            Button(open ? L("로그 접기", "Hide log") : L("로그 보기", "Show log")) { fold.toggleLog(job.path) }
                .buttonStyle(.link).font(.system(size: 11))
            if open { MergeLogView(log: job.log) }
        }
    }
}

// One line for a copy's own review card (CopyReview): phase, stage, time so far, and the log toggle. The buttons stay locked.
struct MergeCompactStatus: View {
    @ObservedObject var job: MergeProgress
    var name = ""
    @ObservedObject private var fold = MergeFold.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(([name].filter { !$0.isEmpty } + [L("자동으로 합치는 중", "Merging by itself"), job.line(context.date)]).joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    Button(fold.logs.contains(job.path) ? L("로그 접기", "Hide log") : L("로그 보기", "Show log")) { fold.toggleLog(job.path) }
                        .buttonStyle(.link).font(.caption)
                }
            }
            if fold.logs.contains(job.path) { MergeLogView(log: job.log) }
        }
    }
}

// Scroll state of one open log (no @State).
private final class MergeLogScroll: ObservableObject { @Published var paused = false }

// The last 200 lines. Attached only while shown: MergeLog's 0.5 s timer exists only between onAppear and onDisappear.
struct MergeLogView: View {
    @ObservedObject var log: MergeLog
    @StateObject private var scroll = MergeLogScroll()

    var body: some View {
        let _ = log.revision
        let lines = log.tail
        VStack(alignment: .leading, spacing: 3) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if lines.isEmpty { Text(L("아직 출력이 없어요.", "No output yet.")).foregroundStyle(.secondary) }
                        ForEach(Array(lines.enumerated()), id: \.offset) { item in
                            Text(item.element).id(item.offset).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .font(.system(size: 10, design: .monospaced)).textSelection(.enabled).padding(6)
                }
                .frame(height: 140).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                .onChange(of: log.revision) { _ in
                    if !scroll.paused, let last = log.tail.indices.last { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            HStack(spacing: 10) {
                Button(scroll.paused ? L("스크롤 계속", "Resume scroll") : L("스크롤 멈춤", "Pause scroll")) { scroll.paused.toggle() }
                Button(L("복사", "Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(log.tail.joined(separator: "\n"), forType: .string)
                }.disabled(lines.isEmpty)
                Text(L("최근 \(MergeLog.maxLines)줄", "Last \(MergeLog.maxLines) lines")).foregroundStyle(.secondary)
            }.buttonStyle(.link).font(.system(size: 10))
        }
        .onAppear { log.attach() }
        .onDisappear { log.detach() }
    }
}
