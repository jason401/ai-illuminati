import Cocoa
import SwiftUI
import AIAccounts
import AIChatRecords
import AILocalization
import AIProjects

// The sidebar's "answering" mark: a small ring turning in the answering AI's color (gray when not known or
// mixed). With macOS Reduce Motion it is a still dot of the same color.
struct RunningRing: View {
    let color: Account.Provider?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let titleColor = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.62, green: 0.78, blue: 1.0, alpha: 1) : NSColor(srgbRed: 0.12, green: 0.40, blue: 0.82, alpha: 1)
    })

    var body: some View {
        let tint = color?.color ?? Color.secondary
        Group {
            if reduceMotion {
                Circle().fill(tint).frame(width: 7, height: 7)
            } else {
                TimelineView(.animation) { context in
                    let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360
                    ZStack {
                        Circle().stroke(tint.opacity(0.25), lineWidth: 1.6)
                        Circle().trim(from: 0, to: 0.3).stroke(tint, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                            .rotationEffect(.degrees(turn))
                    }
                    .frame(width: 9, height: 9)
                }
            }
        }
        .frame(width: 10, height: 10)
    }
}

// Several AIs answering one message at once (Solo.swift): one column each, in the order they were called, with
// its reply as it is written, then the finished reply (or the error in red). Two fit side by side; three or more
// scroll sideways; a narrow window, or "one under the other" (remembered), stacks them.
private final class BusyCardState: ObservableObject {
    @Published var free = false
    @Published var failure: String?
}

// Under the plan answered for work that could not start while another job wrote the project (BusyPlanRun):
// put it on the TODO list, or leave it for the user to ask again. Once the project is free, [지금 실행] does it here; the
// app never starts it by itself. A TODO made from it shows how it goes, its result when it is done.
struct BusyChoiceCard: View {
    let choice: BusyChoice
    let turn: ChatTurn
    let discussion: Discussion
    @ObservedObject private var todos = TodoStore.shared
    @StateObject private var seen = BusyCardState()   // no @State, as above
    private var free: Bool { seen.free }

    var body: some View {
        let room = discussion.currentID
        VStack(alignment: .leading, spacing: 8) {
            switch choice.state {
            case .pending, .later:
                Label(choice.state == .later ? L("보류함 · 계획은 위에 남아 있어요", "Left for later · the plan stays above")
                      : free ? L("이제 프로젝트가 비었어요. 위 계획대로 하려면:", "The project is free now. To do the plan above:")
                      : L("지금은 \(choice.holder)이(가) 이 프로젝트를 쓰고 있어요. 위 계획대로 하려면:", "\(choice.holder) is using this project now. To do the plan above:"),
                      systemImage: free ? "checkmark.circle" : "hourglass")
                    .font(.system(size: 12)).foregroundColor(free ? .green : .orange)
                HStack(spacing: 8) {
                    if free {
                        Button(L("지금 실행", "Run now")) { seen.failure = discussion.busyRunNow(room: room, turn: turn.id) }
                            .help(L("이 채팅에서 바로 작업해요", "Does the work in this chat now"))
                    }
                    Button(L("TODO에 넣기", "Put on TODO list")) { seen.failure = discussion.busyToTodo(room: room, turn: turn.id) }
                        .help(L("실행 중인 TODO 바로 뒤에 넣어요. 시작 버튼을 다시 누를 필요 없어요.", "Goes right after the running TODO; no need to press Start."))
                    if choice.state == .pending {
                        Button(L("나중에 내가 다시 말할게", "I'll ask again later")) { discussion.busyLater(room: room, turn: turn.id) }
                    }
                }
                .controlSize(.small)
            case .todo:
                let item = choice.todo.flatMap { id in todos.snapshot.items.first { $0.id == id } }
                HStack(spacing: 8) {
                    Label(Self.todoLine(item), systemImage: item?.state == .done ? "checkmark.circle.fill" : "checklist")
                        .font(.system(size: 12)).foregroundColor(item?.state == .done ? .green : .secondary)
                    if let item, [.draft, .ready].contains(item.state) {
                        Button(L("취소", "Cancel")) { discussion.busyCancelTodo(room: room, turn: turn.id) }.buttonStyle(.link).font(.system(size: 12))
                    }
                }
                if let result = item?.result, item?.state == .done, !result.isEmpty {
                    Text(ChatText.oneLine(result, 160)).font(.system(size: 12)).foregroundColor(.secondary).textSelection(.enabled)
                }
            case .started:
                Label(L("이 채팅에서 작업을 시작했어요", "The work started in this chat"), systemImage: "hammer")
                    .font(.system(size: 12)).foregroundColor(.secondary)
            }
            if let failure = seen.failure { Text(failure).font(.system(size: 11)).foregroundColor(.orange) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(choice.state == .pending ? 0.08 : 0.03)))
        .onAppear(perform: check)
        .onReceive(NotificationCenter.default.publisher(for: .projectReleased)) { _ in check() }
        .onChange(of: todos.snapshot) { _ in check() }
    }

    static func todoLine(_ item: TodoItem?) -> String {
        switch item?.state {
        case .done?: return L("TODO가 끝났어요", "The TODO is done")
        case .running?, .review?: return L("TODO로 넣었어 · 지금 실행 중", "On the TODO list · running now")
        case .cancelled?: return L("TODO를 취소했어요", "The TODO was cancelled")
        case .needsYou?: return L("TODO가 너를 기다려요 · 보드에서 확인해 주세요", "The TODO waits for you · see the board")
        case nil: return L("TODO를 찾지 못했어요", "TODO not found")
        default: return L("TODO로 넣었어 (실행 중인 TODO 바로 뒤)", "On the TODO list (right after the running TODO)")
        }
    }

    // Whether the project is free now, tried off the main thread (it runs Git): [지금 실행] shows only then.
    private func check() {
        guard choice.state == .pending || choice.state == .later else { return }
        let binding = discussion.soloBinding(discussion.currentID), seen = seen
        DispatchQueue.global(qos: .userInitiated).async {
            let isFree = !ProjectWork.busy(binding)
            DispatchQueue.main.async { seen.free = isFree }
        }
    }
}

struct ParallelAnswers: View {
    var discussion: Discussion? = nil
    let turn: ChatTurn
    let order: [String]
    let highlight: FindHighlight
    let answeredTime: String?
    var reload: ChatMarkdown.Reload?
    @AppStorage("answersSideBySide", store: .app) private var sideBySide = true

    typealias Column = ChatTurn.Column

    var body: some View {
        let columns = turn.columns(order)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer()
                Button(action: { sideBySide.toggle() }) {
                    Label(sideBySide ? L("위아래로 보기", "One under the other") : L("나란히 보기", "Side by side"),
                          systemImage: sideBySide ? "rectangle.split.1x2" : "rectangle.split.2x1")
                        .font(.system(size: 11))
                }
                .buttonStyle(.link)
                .help(L("여러 AI의 답을 나란히 또는 위아래로 보여 줘요. 고른 방식은 기억해요.", "Shows the AIs' replies side by side or one under the other. Your choice is kept."))
            }
            if sideBySide {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        // ViewThatFits measures the ideal width, and a reply's text would report its whole length on one line.
                        ForEach(columns) { column in card(column).frame(minWidth: 280, idealWidth: 280, maxWidth: .infinity, alignment: .topLeading) }
                    }
                    if columns.count > 2 {
                        ScrollView(.horizontal) {
                            HStack(alignment: .top, spacing: 14) {
                                ForEach(columns) { column in card(column).frame(width: 320, alignment: .topLeading) }
                            }
                            .padding(.bottom, 8)
                        }
                        // ViewThatFits measures the ideal width: sideways scrolling needs room for about two columns.
                        .frame(minWidth: 600, idealWidth: 600, maxWidth: .infinity)
                    }
                    stacked(columns)
                }
            } else {
                stacked(columns)
            }
        }
    }

    private func stacked(_ columns: [Column]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(columns) { column in content(column).frame(maxWidth: .infinity, alignment: .leading) }
        }
    }

    private func card(_ column: Column) -> some View {
        content(column)
            .padding(12)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private func content(_ column: Column) -> some View {
        AnswerColumnView(discussion: discussion, turn: turn, column: column, highlight: highlight, answeredTime: answeredTime, reload: reload)
    }
}

struct AnswerColumnView: View {
    var discussion: Discussion? = nil
    let turn: ChatTurn
    let column: ChatTurn.Column
    let highlight: FindHighlight
    let answeredTime: String?
    let reload: ChatMarkdown.Reload?
    var allowsColorMenu = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(Account.Provider.of(speaker: column.name)?.color ?? .secondary).frame(width: 7, height: 7)
                TurnView.named(Text(column.name).font(.system(size: 12, weight: .medium)).foregroundColor(.secondary), model: column.failed ? nil : column.model)
                if column.writing { ProgressView().controlSize(.mini) }
            }
            .aiColorMenu(allowsColorMenu ? Account.Provider.of(speaker: column.name) : nil)
            if let text = column.text {
                let pictures = column.final ? TurnView.finalPictures(turn, final: text) : column.images
                Group {
                    if column.failed { Text(text) } else { MarkdownText(text: text, size: 15, highlight: column.writing ? FindHighlight() : highlight, pictures: pictures, reload: column.writing ? nil : reload, writing: column.writing) }
                }
                .font(.system(size: 15)).lineSpacing(5)
                .foregroundColor(column.failed ? .red : .primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !pictures.isEmpty { PictureList(images: pictures, text: column.failed ? "" : text, size: 160) }
                if column.done && !column.failed {
                    HStack(spacing: 6) {
                        CopyButton(text: text, key: "answer-\(turn.id)-\(column.id)")
                        if let answeredTime { Text(answeredTime).font(.system(size: 11)).foregroundColor(.secondary) }
                        ReplyButton()
                        if let stats = column.stats { TurnView.statsText(stats) }
                    }
                }
            } else {
                Text(column.writing ? L("쓰는 중…", "Writing…") : L("답 없음", "No reply"))
                    .font(.system(size: 13)).foregroundColor(.secondary)
            }
        }
        .replyable(turn, column.final ? "final" : column.entryID?.uuidString ?? "", discussion)
    }
}

// Several views summed up by one AI (Route.swift, OpinionDigest): the summary reads like a plain answer, under who wrote it, then
// one chip per AI (DigestChips), and "Show all" unfolds the answers as they were. Folded by default; the choice is kept with the turn, and a
// synced copy (read only) keeps it for as long as it is open. ⌘F unfolds matching answers only when the panel is unavailable.
private final class DigestFold: ObservableObject { @Published var open: Bool?   /* nil: as saved */ }
struct DigestedAnswers: View {
    @Environment(\.answersAvailable) private var answersAvailable
    let turn: ChatTurn
    let order: [String]
    let digest: String
    let discussion: Discussion
    let highlight: FindHighlight
    let answeredTime: String?
    @StateObject private var fold = DigestFold()

    private func revealQuotedAnswer() {
        guard let target = discussion.navigation.replyTarget, target.turn == turn.id,
              !target.key.hasSuffix(".digest"), !target.key.hasSuffix(".q") else { return }
        fold.open = true
    }

    var body: some View {
        let words = highlight.words.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = ChatFind.digestMatches(turn, order: order, words: words, panelAvailable: answersAvailable)
        let open = Binding(get: { matches.expand || (fold.open ?? (turn.answersOpen == true)) },
                           set: { fold.open = $0; discussion.setAnswersOpen(turn.id, $0) })
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                if let by = turn.digestBy {
                    HStack(spacing: 6) {
                        Circle().fill(Account.Provider.of(speaker: by)?.color ?? .secondary).frame(width: 7, height: 7)
                        TurnView.named(Text(L("\(by) · 의견 정리", "\(by) · summary of the views")).font(.system(size: 12, weight: .medium)).foregroundColor(.secondary),
                                       model: turn.digestModel)
                    }
                    .aiColorMenu(Account.Provider.of(speaker: by))
                }
                MarkdownText(text: digest, size: 15, highlight: highlight)
                    .font(.system(size: 15)).lineSpacing(5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    ReplyButton()
                    CopyButton(text: digest, key: "digest-\(turn.id)")
                    if let answeredTime { Text(answeredTime).font(.system(size: 11)).foregroundColor(.secondary) }
                }
            }
            .replyable(turn, "digest", discussion)
            DigestChips(turn: turn, order: order, discussion: discussion, open: open, matching: Set(matches.answers.compactMap(\.speaker)))
                .onAppear { revealQuotedAnswer() }
                .onChange(of: discussion.navigation.replyTarget) { _ in revealQuotedAnswer() }
            if open.wrappedValue {
                ParallelAnswers(discussion: discussion, turn: turn, order: order, highlight: highlight, answeredTime: answeredTime, reload: discussion.pictureReload(turn.id))
            }
        }
    }
}

// Under a summary, one chip per AI in the order they answered: its color, name and the stance the summary gave it
// (turn.digestStances; none: the name). A chip shows that answer in the right panel (Discussion.showAnswer); a failed one
// shows its error there. "Show all" unfolds every answer below, as before. Too many chips for the width scroll sideways.
struct DigestChips: View {
    @Environment(\.answersAvailable) private var answersAvailable
    let turn: ChatTurn
    let order: [String]
    @ObservedObject var discussion: Discussion   // the selected chip follows discussion.navigation.answersPanel
    let open: Binding<Bool>
    let matching: Set<String>

    var body: some View {
        let columns = turn.columns(order)
        HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                row(columns)
                ScrollView(.horizontal, showsIndicators: false) { row(columns).padding(.vertical, 1) }
            }
            Spacer(minLength: 0)
            Button(open.wrappedValue ? L("접기", "Fold") : L("모두 펼치기", "Show all")) { open.wrappedValue.toggle() }
                .buttonStyle(.link).font(.system(size: 12)).fixedSize()
                .help(open.wrappedValue ? L("아래에 펼친 답들을 접어요", "Folds the answers below") : L("모든 AI의 답을 이 아래에 펼쳐요", "Shows every AI's answer below"))
        }
    }

    private func row(_ columns: [ChatTurn.Column]) -> some View {
        HStack(spacing: 6) { ForEach(columns) { chip($0) } }.fixedSize()
    }

    private func chip(_ column: ChatTurn.Column) -> some View {
        let stance = column.failed ? L("실패", "failed") : turn.digestStances?[column.name]
        let selected = answersAvailable && discussion.navigation.answersPanel?.turnID == turn.id && discussion.navigation.answersPanel?.speaker == column.name
        return Button(action: { discussion.navigation.showAnswer(turn: turn.id, speaker: column.name) }) {
            HStack(spacing: 5) {
                Circle().fill(Account.Provider.of(speaker: column.name)?.color ?? .secondary).frame(width: 7, height: 7)
                Text(stance.map { "\(column.name) \($0)" } ?? column.name)
                    .font(.system(size: 12)).foregroundColor(column.failed ? .secondary : .primary).lineLimit(1)
                if !column.failed && matching.contains(column.name) { Circle().fill(Color.yellow).frame(width: 6, height: 6) }
            }
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.accentColor, lineWidth: 1.5).opacity(selected ? 1 : 0))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!answersAvailable)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(answersAvailable ? L("오른쪽에 이 AI의 답을 열어요", "Opens this AI's answer on the right")
              : L("모두 펼치기로 아래에서 답을 볼 수 있어요", "Use Show all to read the answers below"))
    }
}

// What an AI saved to memory in this answer (Memory.swift), with Undo.
// The project AI's steps: folded, one line ("3/5 · 테스트 실행 · test [7/9] Compile app tests"); unfolded, every step
// with its state and how long it took (the current one counts up), and under it the test/build stage it is in.
// (Folded state in an ObservableObject: this Mac's Command Line Tools cannot build SwiftUI's @State macro.)
private final class WorkPlanFold: ObservableObject {
    @Published var expanded: Bool
    init(_ expanded: Bool) { self.expanded = expanded }
}
struct WorkPlanView: View {
    let steps: [WorkStep]
    let note: String?
    let running: Bool
    @StateObject private var fold: WorkPlanFold
    // `expanded`: opened from a Goal turn's line (GoalTurnLine), whose click already asked for the steps.
    init(steps: [WorkStep], note: String?, running: Bool, expanded: Bool = false) {
        self.steps = steps; self.note = note; self.running = running
        _fold = StateObject(wrappedValue: WorkPlanFold(expanded))
    }

    var body: some View {
        // Times count up only while the work runs; a saved or interrupted turn shows no live time.
        TimelineView(.periodic(from: .now, by: running ? 1 : 3600)) { context in content(context.date) }
    }

    private func content(_ now: Date) -> some View {
        let done = steps.filter { $0.status == .done }.count
        let current = steps.last { $0.status == .doing } ?? steps.first { $0.status == .blocked }
        return DisclosureGroup(isExpanded: $fold.expanded) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: Self.icon(step.status)).foregroundColor(Self.color(step.status)).frame(width: 14)
                        Text(step.text).foregroundColor(step.status == .done ? .secondary : .primary).lineLimit(3)
                        Spacer(minLength: 8)
                        if let time = Self.duration(step, now: now, running: running) {
                            Text(time).foregroundColor(.secondary).monospacedDigit()
                        }
                    }
                    if running, step.status == .doing, let sub = step.sub {
                        HStack(spacing: 6) {
                            Text(sub).foregroundColor(.secondary).lineLimit(1)
                            Spacer(minLength: 8)
                            if let since = step.subStarted { Text(Self.clock(now.timeIntervalSince(since))).foregroundColor(.secondary).monospacedDigit() }
                        }
                        .font(.system(size: 11)).padding(.leading, 20)
                    }
                }
                if let note { Text(L("바뀐 이유: ", "Changed: ") + note).foregroundColor(.secondary).lineLimit(2).padding(.top, 2) }
            }
            .padding(.top, 4)
        } label: {
            Text(L("작업 \(done)/\(steps.count)", "Steps \(done)/\(steps.count)")
                 + (running ? current.map { " · " + $0.text + ($0.status == .doing ? $0.sub.map { " · " + $0 } ?? "" : "") } ?? "" : ""))
                .lineLimit(1)
                // The arrow alone is too small to hit: the whole line folds and unfolds.
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                .onTapGesture { withAnimation(.easeInOut(duration: 0.15)) { fold.expanded.toggle() } }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    // Done or blocked: how long it took. Doing: so far, only while running. No start time (older chats): nothing.
    static func duration(_ step: WorkStep, now: Date, running: Bool) -> String? {
        guard let started = step.started else { return nil }
        if let ended = step.ended { return clock(ended.timeIntervalSince(started)) }
        return running && step.status == .doing ? clock(now.timeIntervalSince(started)) : nil
    }
    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func icon(_ status: WorkStep.Status) -> String {
        switch status {
        case .done: return "checkmark.circle.fill"
        case .doing: return "circle.dotted"
        case .blocked: return "exclamationmark.circle"
        case .todo: return "circle"
        }
    }
    static func color(_ status: WorkStep.Status) -> Color {
        switch status {
        case .done: return .green
        case .doing: return .accentColor
        case .blocked: return .orange
        case .todo: return .secondary
        }
    }
}

// A Goal turn's steps (ChatTurn.goalNote): one line, "› 이 턴: #1 완료 · #2 진행 중 (작업 기록 5개)"; clicked, the Steps card
// under it as before. Folded by default, per turn (no @State, as above).
private final class GoalTurnFold: ObservableObject { @Published var unfolded = GoalTurnLine.startsUnfolded }
struct GoalTurnLine: View {
    let note: String
    let plan: [WorkStep]
    let planNote: String?
    let running: Bool
    @StateObject private var fold = GoalTurnFold()
    static var startsUnfolded = false   // previews

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeInOut(duration: 0.15)) { fold.unfolded.toggle() } } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(fold.unfolded && !plan.isEmpty ? 90 : 0))
                    Text(L("이 턴: ", "This turn: ") + note).lineLimit(1)
                    // The count stays whole when a long line is cut.
                    if !plan.isEmpty { Text(L("(작업 기록 \(plan.count)개)", "(\(plan.count) logged steps)")).fixedSize() }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(plan.isEmpty)
            .font(.system(size: 11.5)).foregroundColor(.secondary)
            .help(L("작업 기록 펼치기/접기", "Show or hide the work log"))
            if fold.unfolded, !plan.isEmpty { WorkPlanView(steps: plan, note: planNote, running: running, expanded: true) }
        }
    }
}

// Changes whose Undo did not go through (no @State, as above).
private final class UndoFailures: ObservableObject { @Published var ids: Set<UUID> = [] }

struct RememberedLine: View {
    let turnID: UUID
    @ObservedObject var memory = MemoryStore.shared
    @StateObject private var failed = UndoFailures()

    var body: some View {
        let saved = memory.data.items.filter { $0.turn == turnID }
        let changed = memory.data.history.filter { $0.turn == turnID }
        if !saved.isEmpty || !changed.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(saved) { item in
                    HStack(spacing: 6) {
                        Image(systemName: "brain.head.profile").foregroundColor(.secondary)
                        Text(L("기억함: ", "Remembered: ") + item.text).foregroundColor(.secondary).lineLimit(2)
                        Button(L("취소", "Undo")) { memory.remove(item.id) }
                            .buttonStyle(.link)
                            .help(L("이 기억을 지워요.", "Removes this from memory."))
                    }
                    .font(.system(size: 11))
                }
                ForEach(changed) { change in
                    HStack(spacing: 6) {
                        Image(systemName: "brain.head.profile").foregroundColor(.secondary)
                        Text(change.new.map { L("기억 고침: ", "Memory changed: ") + change.old.text + " → " + $0 }
                             ?? L("기억 지움: ", "Forgot: ") + change.old.text).foregroundColor(.secondary).lineLimit(2)
                        Button(L("취소", "Undo")) { if !memory.undo(change.id) { failed.ids.insert(change.id) } }
                            .buttonStyle(.link)
                            .help(L("예전 기억으로 되돌려요.", "Puts the earlier memory back."))
                        if failed.ids.contains(change.id) {
                            Text(L("되돌리지 못했어요 (그 뒤 바뀌었거나 저장 실패)", "Could not undo (changed since, or not saved)")).foregroundColor(.orange)
                        }
                    }
                    .font(.system(size: 11))
                }
            }
        }
    }
}

struct KnowledgeCandidateLine: View {
    let chatID: UUID
    let turnID: UUID
    @ObservedObject private var candidates = KnowledgeCandidates.shared
    @StateObject private var failures = UndoFailures()

    var body: some View {
        if let id = candidates.pending(chat: chatID, turn: turnID) {
            HStack(spacing: 6) {
                Label(L("후보로 올림", "Proposed for review"), systemImage: "tray")
                    .foregroundColor(.secondary)
                Button(L("취소", "Undo")) {
                    if !candidates.drop(id, chat: chatID, turn: turnID) { failures.ids.insert(id) }
                }
                .buttonStyle(.link)
                if failures.ids.contains(id) {
                    Text(L("후보를 취소하지 못했어요.", "Could not withdraw the candidate.")).foregroundColor(.orange)
                }
            }
            .font(.system(size: 11))
        }
    }
}

struct SkillChangedLine: View {
    let turnID: UUID
    let project: String?
    @ObservedObject private var global = SkillStore.shared
    @ObservedObject private var projects = ProjectSkillStore.shared
    @StateObject private var failed = UndoFailures()

    var body: some View {
        let globalChanges = SkillLink.changes(global.history(), for: turnID)
        let projectChanges = project.map { SkillLink.changes(projects.history($0), for: turnID) } ?? []
        if !globalChanges.isEmpty || !projectChanges.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(globalChanges) { line($0, project: nil) }
                ForEach(projectChanges) { line($0, project: project) }
            }
        }
    }

    private func line(_ change: SkillHistoryEntry, project: String?) -> some View {
        let label: String
        switch change.action {
        case .add: label = L("스킬 저장함", "Skill saved")
        case .update: label = L("스킬 고침", "Skill updated")
        default: label = L("스킬 지움", "Skill deleted")
        }
        return HStack(spacing: 6) {
            Image(systemName: "list.bullet.rectangle").foregroundColor(.secondary)
            Text(label + " · " + (change.name ?? "")).foregroundColor(.secondary).lineLimit(2)
            Button(L("취소", "Undo")) {
                if case .undone = SkillLink.undo(change, project: project) { failed.ids.remove(change.id) }
                else { failed.ids.insert(change.id) }
            }
            .buttonStyle(.link)
            .help(L("이 스킬 변경을 되돌려요.", "Reverts this skill change."))
            if failed.ids.contains(change.id) {
                Text(L("스킬 변경을 되돌리지 못했어요.", "Could not undo the skill change.")).foregroundColor(.orange)
            }
        }
        .font(.system(size: 11))
    }
}

// What the AIs saved to project memory while answering this message (ProjectMemoryLink.swift). Changing or undoing
// notes belongs to the project's info tab.
struct ProjectRememberedLine: View {
    let turnID: UUID
    let project: String
    @ObservedObject var memory = ProjectMemoryStore.shared

    var body: some View {
        let _ = memory.revision
        let saved = memory.notes(project).filter { $0.message == turnID }
        if !saved.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(saved) { note in
                    HStack(spacing: 6) {
                        Image(systemName: "folder.badge.person.crop").foregroundColor(.secondary)
                        Text(L("프로젝트 기억에 저장: ", "Saved to project memory: ") + note.text + (note.replaces != nil ? L(" (이전 메모 대체)", " (replaces an earlier note)") : ""))
                            .foregroundColor(.secondary).lineLimit(2)
                    }
                    .font(.system(size: 11))
                }
            }
        }
    }
}
