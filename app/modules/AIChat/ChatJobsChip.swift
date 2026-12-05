import Combine
import SwiftUI
import AILocalization
import AIProjects

struct ChatJobsChip: View {
    let room: UUID
    @StateObject private var list: ChatJobList

    init(room: UUID) {
        self.room = room
        _list = StateObject(wrappedValue: ChatJobList(room: room))
    }

    var body: some View {
        if !list.jobs.isEmpty {
            let count = list.jobs.count
            Button { list.open = true } label: {
                Label(L("작업 \(count)개", count == 1 ? "1 job" : "\(count) jobs"), systemImage: "hourglass")
                    .font(.system(size: 12)).frame(minHeight: 24)
            }
            .buttonStyle(.plainHit).foregroundColor(.accentColor).fixedSize()
            .help(L("이 채팅에서 실행 중인 작업 보기", "Show jobs running in this chat"))
            .popover(isPresented: $list.open, arrowEdge: .bottom) { ChatJobsPanel(room: room, jobs: list.jobs) }
        }
    }
}

private final class ChatJobList: ObservableObject {
    @Published private(set) var jobs: [JobLink.RunningJob]
    @Published var open = false
    private var changes: AnyCancellable?

    init(room: UUID) {
        jobs = JobLink.shared.running(room: room)
        let center = NotificationCenter.default
        changes = center.publisher(for: .projectJobStarted).merge(with: center.publisher(for: .projectJobEnded))
            .filter { $0.userInfo?["room"] as? UUID == room }
            .sink { [weak self] _ in
                guard let self else { return }
                jobs = JobLink.shared.running(room: room)
                if jobs.isEmpty { open = false }
            }
    }
}

struct ChatJobsPanel: View {
    let room: UUID
    let jobs: [JobLink.RunningJob]
    @StateObject private var state = ChatJobsPanelState()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let logJob = state.logJob {
                HStack {
                    Button(L("작업 목록", "Job list")) { state.logJob = nil }
                    Spacer()
                    Button(L("새로고침", "Refresh")) { openLog(logJob) }
                }
                Text(L("작업 로그 · 최근 최대 200줄", "Job log · up to 200 recent lines")).font(.headline)
                if let log = state.log {
                    ScrollView {
                        Text(verbatim: log).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 210)
                } else {
                    Text(L("작업 로그를 읽을 수 없어요.", "Could not read the job log.")).foregroundColor(.secondary)
                }
            } else {
                Text(L("실행 중인 작업", "Running jobs")).font(.headline)
                ForEach(jobs) { job in
                    if job.id != jobs.first?.id { Divider() }
                    row(job)
                }
            }
        }
        .frame(width: 330, alignment: .leading)
        .padding(14)
    }

    private func row(_ job: JobLink.RunningJob) -> some View {
        let command = job.command.prefix(160).split(whereSeparator: \.isNewline).joined(separator: " ")
            + (job.command.count > 160 ? "…" : "")
        return VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: command).font(.system(size: 12, design: .monospaced)).lineLimit(1)
            HStack(spacing: 8) {
                Text(job.started, style: .timer)
                    .monospacedDigit().foregroundColor(.secondary)
                    .help(L("경과 시간", "Elapsed time"))
                Spacer()
                Button(L("로그 열기", "Open log")) { openLog(job.id) }
                Button(state.stopping.contains(job.id) ? L("멈추는 중…", "Stopping…") : L("멈춤", "Stop")) { stop(job.id) }
                    .disabled(state.stopping.contains(job.id))
            }
            .font(.system(size: 12))
            if state.failed.contains(job.id) {
                Text(L("작업을 멈추지 못했어요.", "Could not stop the job."))
                    .font(.system(size: 11)).foregroundColor(.secondary)
            }
        }
    }

    private func openLog(_ id: String) {
        state.log = JobLink.shared.recentLog(id: id, room: room)
        state.logJob = id
    }

    private func stop(_ id: String) {
        state.failed.remove(id)
        state.stopping.insert(id)
        DispatchQueue.global(qos: .userInitiated).async {
            let stopped = JobLink.shared.stop(id: id, room: room)
            DispatchQueue.main.async {
                state.stopping.remove(id)
                if !stopped { state.failed.insert(id) }
            }
        }
    }
}

private final class ChatJobsPanelState: ObservableObject {
    @Published var stopping: Set<String> = []
    @Published var failed: Set<String> = []
    @Published var logJob: String?
    @Published var log: String?
}
