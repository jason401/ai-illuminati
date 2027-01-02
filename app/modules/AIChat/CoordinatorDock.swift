import SwiftUI
import AIAccounts
import AILocalization
import AIProjects

// Independent disclosure per chat and work item. The command line tools cannot build SwiftUI's @State macro.
final class CoordinatorFold: ObservableObject {
    static let shared = CoordinatorFold()
    @Published private var open: [UUID: [String: Bool]] = [:]
    func unfolded(_ room: UUID, _ item: String, standard: Bool = CoordinatorDock.startsUnfolded) -> Bool { open[room]?[item] ?? standard }
    func toggle(_ room: UUID, _ item: String, standard: Bool = CoordinatorDock.startsUnfolded) {
        let next = !unfolded(room, item, standard: standard)
        open[room, default: [:]][item] = next
    }
}

// Project controls stay visible above the scrollable list of active work items.
struct CoordinatorDock: View {
    @ObservedObject var discussion: Discussion
    @ObservedObject private var center = CoordinatorCenter.shared
    @ObservedObject private var layout = ChatLayout.shared
    @ObservedObject private var fold = CoordinatorFold.shared
    static var startsUnfolded = false   // previews

    // Shown instead of the goal card in a coordinator chat while the switch is on.
    static func shown(_ chat: Conversation) -> Bool { chat.coordinatorOf != nil && CoordinatorCenter.enabled }

    static func showsPlan(_ ledger: Ledger, saveFailed: Bool) -> Bool {
        saveFailed || ledger.paused != nil || ledger.pendingOperation != nil || !ledger.items.isEmpty
    }

    static func recentChanges(_ ledger: Ledger, item: String) -> [LedgerDecision] {
        ledger.decisions.filter { $0.item == item && $0.what != "note" }.suffix(3).reversed()
    }

    var body: some View {
        let chat = discussion.current
        if let key = chat.coordinatorOf {
            VStack(spacing: 4) {
                if center.saveFailures.contains(key) {
                    HStack {
                        Text(L("계획 저장 오류 · 자동 진행 보류", "Plan storage error · automation paused")).foregroundStyle(.orange)
                        Button(L("다시 확인", "Retry")) {
                            discussion.store.retrySaves()
                            let store = center.store(project: key)
                            if center.ledgers[key] == nil, !FileManager.default.fileExists(atPath: store.url.path),
                               discussion.current.id == chat.id, chat.turns.isEmpty {
                                _ = try? store.update(new: Ledger(project: key, room: chat.id)) { _ in }
                            }
                            if let plan = store.load(), plan.room != chat.id, discussion.current.id == chat.id,
                               !discussion.conversations.contains(where: { $0.id == plan.room && $0.coordinatorOf == key }) {
                                _ = try? store.update { p in
                                    p.room = chat.id
                                    p.paused = "Plan reattached. Check the retained work before continuing."
                                }
                            }
                            if center.retry(project: key) { discussion.coordinators.recover() }
                        }
                    }
                }
                if let ledger = center.ledgers[key], Self.showsPlan(ledger, saveFailed: center.saveFailures.contains(key)) {
                    if let operation = ledger.pendingOperation, !CoordinatorShip.running(key), !discussion.runningRooms.contains(chat.id) {
                        HStack {
                            Text(L("Git 상태 확인 필요", "Check Git before continuing") + " · " + operation).lineLimit(2)
                            Button(L("Git 확인 완료", "I checked Git")) {
                                guard !CoordinatorShip.running(key) else { return }
                                _ = try? center.store(project: key).update { l in
                                    guard l.pendingOperation == operation else { return }
                                    l.pendingOperation = nil
                                    l.paused = "Check the result before continuing"
                                }
                                // recover skipped this plan's running steps while the operation was open.
                                discussion.coordinators.recover()
                            }
                        }
                    } else if CoordinatorShip.running(key) || ledger.steps.contains(where: { $0.state == .running }) {
                        Button(L("프로젝트 작업 중지", "Stop project work")) { discussion.coordinators.stop(chat.id) }
                    }
                    if !ledger.items.isEmpty || ledger.paused != nil { card(ledger) }
                }
            }
            .onAppear { center.refresh(project: key, root: chat.workspace?.project?.root) }
            .onChange(of: key) { center.refresh(project: $0, root: discussion.current.workspace?.project?.root) }
        }
    }

    static func color(_ state: StepState) -> Color {
        switch state {
        case .planned: return .gray
        case .running: return .blue
        case .review: return .orange
        case .done: return .green
        case .failed: return .red
        case .dropped: return .secondary.opacity(0.4)
        }
    }
    static func label(_ state: StepState) -> String {
        switch state {
        case .planned: return L("대기", "planned")
        case .running: return L("작업 중", "running")
        case .review: return L("검토 대기", "in review")
        case .done: return L("완료", "done")
        case .failed: return L("실패", "failed")
        case .dropped: return L("뺌", "dropped")
        }
    }

    private func card(_ ledger: Ledger) -> some View {
        let room = discussion.currentID
        let limit = layout.short ? 5 : 10
        let count = ledger.items.reduce(0) { total, item in
            guard fold.unfolded(room, item.id) else { return total + 1 }
            return total + 1 + ledger.steps.filter { $0.item == item.id }.count
                + Self.recentChanges(ledger, item: item.id).count + (item.doneWhen.isEmpty ? 0 : 1)
        }
        let rows = VStack(alignment: .leading, spacing: 5) {
            ForEach(ledger.items) { item in
                itemRow(item, ledger: ledger, room: room)
            }
        }
        return VStack(alignment: .leading, spacing: 4) {
            if let paused = ledger.paused {
                Text(L("멈춤: ", "Paused: ") + paused + L(" · 메시지를 보내면 이어서 해요", " · send a message to go on"))
                    .font(.system(size: 11)).foregroundStyle(Color.orange).lineLimit(2)
            }
            if count > limit {
                ScrollView { rows.frame(maxWidth: .infinity, alignment: .leading) }.frame(height: CGFloat(limit) * 19)
            } else { rows }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background((ledger.paused != nil ? Color.yellow : Color.accentColor).opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .padding(.bottom, 2)
    }

    private func itemRow(_ item: WorkItem, ledger: Ledger, room: UUID) -> some View {
        let steps = ledger.steps.filter { $0.item == item.id }
        let live = steps.filter { $0.state != .dropped }
        let done = live.filter { $0.state == .done }.count
        let unfolded = fold.unfolded(room, item.id)
        return VStack(alignment: .leading, spacing: 3) {
            Button { withAnimation(.easeInOut(duration: 0.15)) { fold.toggle(room, item.id) } } label: { HStack(spacing: 8) {
                Image(systemName: unfolded ? "chevron.down" : "chevron.right").frame(width: 14).foregroundStyle(.secondary)
                Text("\(item.id) \(done)/\(live.count) ·").fontWeight(.semibold).fixedSize()
                Text(item.goal.isEmpty ? L("목표 없음", "No goal yet") : item.goal).lineLimit(1)
                Spacer(minLength: 4)
                if item.state == .shipping {
                    Text(L("검사·푸시 중", "Shipping")).foregroundStyle(.secondary)
                } else if live.contains(where: { $0.state == .running }) {
                    Circle().fill(Self.color(.running)).frame(width: 7, height: 7).help(Self.label(.running))
                }
            }.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help(unfolded ? L("접기", "Fold") : L("단계 보기", "Show steps"))
            .font(.system(size: 12))
            if unfolded {
                if !item.doneWhen.isEmpty {
                    Text(L("완료 조건 ", "Done when ") + "\(item.doneWhen.count): " + item.doneWhen.joined(separator: " · "))
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).padding(.leading, 22)
                        .help(item.doneWhen.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))
                }
                ForEach(steps) { row($0) }
                let decisions = Self.recentChanges(ledger, item: item.id)
                if !decisions.isEmpty {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(decisions.enumerated()), id: \.offset) { _, d in
                            Text("· " + d.why + " (" + d.what + ")").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .padding(.leading, 22).padding(.top, 2)
                }
            }
        }
    }

    private func row(_ step: LedgerStep) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(Self.color(step.state)).frame(width: 7, height: 7).frame(width: 14)
                .help(Self.label(step.state))
            Text(step.id + " " + step.title).strikethrough(step.state == .dropped)
                .foregroundStyle(step.state == .done || step.state == .dropped ? .secondary : .primary).lineLimit(1).layoutPriority(1)
            if step.attempts > 0 { Text("×\(step.attempts)").font(.system(size: 10)).foregroundStyle(Color.red.opacity(0.8)).fixedSize() }
            Spacer(minLength: 4)
            if let commit = step.commit { Text(String(commit.prefix(7))).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).fixedSize() }
            if let room = step.room, discussion.conversations.contains(where: { $0.id == room }) {
                Button { discussion.open(room) } label: { Image(systemName: "arrow.right.circle") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help(L("에이전트 대화 열기", "Open the agent chat"))
            }
        }
        .font(.system(size: 12))
        .help(([Self.label(step.state), step.scope.joined(separator: ", ")] + (step.lastFailure.map { [$0] } ?? [])).joined(separator: "\n"))
    }
}
