import Cocoa
import SwiftUI
import AIAccounts
import AIChatRecords
import AILocalization
import AIRuntime
import AIWorkspace
import AIProjects

// Mode 4: the choices, and once everyone has voted, a bar per choice (the leading choice in the accent color).
private struct VoteResultView: View {
    let options: [String]
    let votes: [VoteBallot]?

    var body: some View {
        let counts = VoteCount.tally(votes ?? [], options: options.count)
        let total = max(counts.reduce(0, +), 1)
        let top = counts.max() ?? 0
        VStack(alignment: .leading, spacing: 7) {
            ForEach(options.indices, id: \.self) { i in
                let leading = votes != nil && top > 0 && counts[i] == top
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(i + 1). " + options[i]).fontWeight(leading ? .semibold : .regular)
                        Spacer(minLength: 8)
                        if votes != nil {
                            Text(L("\(counts[i])표", "\(counts[i])")).monospacedDigit().foregroundColor(.secondary)
                        }
                    }
                    if votes != nil {
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.secondary.opacity(0.15))
                                Capsule().fill(leading ? Color.accentColor : Color.secondary.opacity(0.5))
                                    .frame(width: geometry.size.width * CGFloat(counts[i]) / CGFloat(total))
                            }
                        }
                        .frame(height: 6)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(10)
    }
}

// A thin line where the chat switched to another mode.
struct ModeChangeMarker: View {
    let mode: Int
    var version: Int? = 2

    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(Color.secondary.opacity(0.3)).frame(height: 1)
            Text(L("\(Self.display(mode, version))(으)로 바뀜", "Switched to \(Self.display(mode, version))"))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize()
            Rectangle().fill(Color.secondary.opacity(0.3)).frame(height: 1)
        }
    }

    static func display(_ mode: Int, _ version: Int?) -> String {
        guard version != 2 else { return name(mode) }
        return L("이전 모드 \(mode)", "Legacy mode \(mode)")
    }

    static func name(_ mode: Int) -> String {
        switch mode {
        case 0: return L("기본 대화 (AI 한 명)", "Plain chat (one AI)")
        case 4: return L("모드4 · 투표", "Mode 4 · Vote")
        case 3: return L("모드3 · 협업", "Mode 3 · Collaboration")
        case 2: return L("모드2 · 비판 토론", "Mode 2 · Critical debate")
        default: return L("모드1 · 토론", "Mode 1 · Discussion")
        }
    }
}

// Each turn gets only the values it shows, and redraws only when they change: with the whole Discussion
// observed, any change (typing, the scroll-to-bottom button) redrew every turn of a long chat.
struct TurnView: View, Equatable {
    let turn: ChatTurn
    let discussion: Discussion   // for actions only; not observed
    let busy: Bool               // running or importing materials
    let openEntries: Set<UUID>   // this turn's unfolded AI replies
    let accountLabels: [String: String]
    let chatFolder: String
    let language: AppLanguage
    let askedTime: String?       // "오후 3:12" under the message
    let answeredTime: String?    // the same next to the answer's Copy
    var wakeDetails: [String] = []
    var quote: QuoteLine?
    var questions: [QuoteLine] = []
    var flash: String?
    var last = false             // the chat's newest turn: it may be run again in the other mode
    var diffTurns: [TurnDiff] = []
    var highlight = FindHighlight()   // ⌘F words, for turns that have them

    static func == (a: TurnView, b: TurnView) -> Bool {
        a.wakeDetails == b.wakeDetails && a.quote == b.quote && a.questions == b.questions && a.flash == b.flash && a.turn == b.turn && a.busy == b.busy && a.openEntries == b.openEntries && a.last == b.last && a.highlight == b.highlight
            && a.accountLabels == b.accountLabels && a.chatFolder == b.chatFolder && a.language == b.language
            && a.askedTime == b.askedTime && a.answeredTime == b.answeredTime && a.diffTurns == b.diffTurns
    }

    // "· 7분째" and, with no news for 2 minutes or more, "· 마지막 활동 3분 전".
    static func timing(asked: Date, last: Date?, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(asked) / 60))
        var text = minutes < 1 ? L("· 방금 시작", "· just started") : L("· \(minutes)분째", "· \(minutes) min")
        if let last, now.timeIntervalSince(last) >= 120 {
            text += L(" · 마지막 활동 \(Int(now.timeIntervalSince(last) / 60))분 전", " · last activity \(Int(now.timeIntervalSince(last) / 60)) min ago")
        }
        return text
    }

    // A collaboration result, the final deliverable or a changed file: on the right as a tab (FileLinks), or asked
    // first when it is outside the chat's folders (screen work, not the run's).
    private func openArtifact(_ path: String) { FileTabs.open(path, in: discussion) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let line = turn.wakeLine, discussion.current.coordinatorOf != nil {
                HStack(spacing: 10) {
                    Text(line).font(.system(size: 12, weight: .medium)).foregroundColor(line.hasPrefix("✓") ? .mint : .secondary)
                    Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1)
                }
                .help(wakeDetails.joined(separator: "\n"))
                if wakeDetails.count > 1 {
                    DisclosureGroup(L("작업별 질문 보기", "Questions by task")) {
                        ForEach(wakeDetails, id: \.self) { detail in
                            Text(detail).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.font(.caption).foregroundColor(.secondary)
                }
            } else {
            // The user's side, all on the right like the desktop apps: attached pictures, the message,
            // who was called with @, and Copy.
            VStack(alignment: .trailing, spacing: 6) {
                if let images = turn.images, !images.isEmpty {
                    // On the right while they fit on one line; more scroll sideways across the whole width.
                    ViewThatFits(in: .horizontal) {
                        attachedImages(images)
                        ScrollView(.horizontal, showsIndicators: false) { attachedImages(images) }
                    }
                    .padding(.bottom, 2)
                }
                if let quote {
                    QuoteBar(title: quote.title, text: quote.text, jump: quote.turn == nil ? nil : { discussion.visit(quote, from: turn.id) })
                }
                HStack {
                    Spacer(minLength: 120)
                    Text(highlight.apply(AttributedString(turn.question)))
                        .font(.system(size: 14))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 18))
                }
                // Sent while it answered and read by the AI in this answer (steering).
                ForEach(Array((turn.followUps ?? []).enumerated()), id: \.offset) { _, text in
                    HStack {
                        Spacer(minLength: 120)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("답하는 중에 바로 전달됨", "Delivered live while answering")).font(.system(size: 11)).foregroundColor(.secondary)
                            Text(highlight.apply(AttributedString(text))).font(.system(size: 14)).lineSpacing(3).textSelection(.enabled)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 18))
                    }
                }
                HStack(spacing: 6) {
                    Spacer()
                    if let mentions = turn.mentions, !mentions.isEmpty {
                        // Called with @: who was asked, under the message.
                        Text("@ " + mentions.map { accountLabels[$0] ?? $0 }.joined(separator: ", "))
                            .font(.system(size: 11)).foregroundColor(.secondary)
                    }
                    if let askedTime { timeText(askedTime) }
                    CopyButton(text: turn.question, key: "question-\(turn.id)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .background(Color.blue.opacity(flash == turn.id.uuidString + ".q" ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 12))
            .id(turn.id.uuidString + ".q")
            }
            if !turn.status.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    if turn.waitingApproval == true {
                        Text(L("승인 대기 중 · 아래 카드에서 허용하거나 거절하세요", "Waiting for your approval · allow or deny on the card below")).foregroundColor(.orange)
                    } else {
                        Text(turn.activity ?? turn.status).foregroundColor(.secondary)
                    }
                    // Project work: how long it has run and, after a quiet spell, when the AI last did something.
                    if turn.plan != nil || turn.lastActivityAt != nil, let asked = turn.askedAt {
                        TimelineView(.periodic(from: .now, by: 15)) { context in
                            Text(Self.timing(asked: asked, last: turn.waitingApproval == true ? nil : turn.lastActivityAt, now: context.date))
                                .foregroundColor(.secondary).monospacedDigit()
                        }
                    }
                }
                .font(turn.mode == 0 ? .system(size: 12) : .body)
                // Project work: the latest tool result, under what the AI is doing now.
                if let latest = turn.projectLog?.last {
                    Text(latest).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(2)
                }
            }
            // A Goal turn: the goal card above the message box is the list, so the steps fold into what this turn did to it.
            if let note = turn.goalNote {
                GoalTurnLine(note: note, plan: turn.plan ?? [], planNote: turn.planNote, running: !turn.status.isEmpty)
            } else if let plan = turn.plan, !plan.isEmpty {
                WorkPlanView(steps: plan, note: turn.planNote, running: !turn.status.isEmpty)
            }
            // A paper project: the app's paper_check after this answer (errors left: the work is not done).
            if let check = turn.paperCheck {
                Label(check.summary + (check.errors > 0 ? L(" — 오류가 남아 있어 완료가 아니에요", " — errors remain, so the work is not done") : ""),
                      systemImage: check.errors > 0 ? "exclamationmark.triangle" : "checkmark.seal")
                    .font(.system(size: 11)).foregroundColor(check.errors > 0 ? .orange : .secondary).lineLimit(2)
                    .help(check.lines.prefix(12).joined(separator: "\n"))
            }
            // The chat's notes this answer wrote (ChatNoteTools): the app's card for each, with Open and Undo.
            ForEach(Array((turn.noteWrites ?? []).enumerated()), id: \.offset) { k, write in
                NoteWriteCard(write: write, open: { discussion.openNote(write.note) }, undo: { discussion.undoNoteWrite(turn.id, k) })
            }
            // Jobs this answer started (job_start) that ended later, one line each.
            ForEach(Array((turn.jobNotes ?? []).enumerated()), id: \.offset) { _, line in
                Label(line, systemImage: "clock.badge.checkmark").font(.system(size: 11)).foregroundColor(.secondary)
                    .textSelection(.enabled).lineLimit(2)
            }
            if let error = turn.error {
                Text(error).foregroundColor(.red)
                if last && !busy && discussion.canRetry(turn) {
                    Button(L("다시 시도", "Try again")) { discussion.retry(turn) }
                        .buttonStyle(.link).font(.system(size: 12))
                        .help(turn.cutOff == true ? L("같은 메시지를 다시 보내요. AI가 끊긴 답을 보고 이어서 답해요.", "Sends the same message again: the AI sees the cut-off reply and continues it.")
                                                  : L("같은 메시지를 다시 보내요.", "Sends the same message again."))
                }
            }
            if (turn.modeVersion == 2 && (1...2).contains(turn.mode ?? 1)) || (turn.modeVersion == nil && turn.mode == 3) {
                Text(L("AI 발언 \(turn.entries.count)/\(turn.maxTurns ?? 9)", "AI turns \(turn.entries.count)/\(turn.maxTurns ?? 9)")
                     + (turn.turnsPerAI.map { L(" (AI마다 \($0)회)", " (\($0) each)") } ?? ""))
                    .font(.caption).foregroundColor(.secondary)
                if let focus = turn.debateFocus { Text(L("다음 논점: ", "Next focus: ") + focus).font(.callout).lineLimit(2).foregroundColor(.secondary) }
                if let reason = turn.endReason { Text(L("종료 이유: ", "End reason: ") + reason).font(.callout).foregroundColor(.secondary) }
            }
            if turn.modeVersion == 2 && turn.mode == 3, let coverage = turn.endReason {
                Text(coverage).font(.caption).foregroundColor(.secondary)
            }
            if turn.mode != 0, let changes = turn.workspaceChanges {
                changesView(changes, title: L("실제 변경 파일 \(changes.count)개", "\(changes.count) changed files"))
            }
            // Plain chat: Undo only when the answer changed a linked folder (the chat's own folder is not backed up).
            if turn.projectCommitted != true, turn.projectPushed != true, let backupPath = turn.backupPath, FileManager.default.fileExists(atPath: backupPath) && (turn.mode != 0 || (turn.workspaceChanges ?? []).contains { !$0.path.hasPrefix(chatFolder + "/") }) {
                Button(turn.undone == true ? L("되돌림 완료", "Restored") : L("되돌리기", "Undo file changes")) { discussion.undoWorkspace(turn) }
                    .disabled(turn.undone == true || busy)
            }
            // The turn's one menu: comparisons, and files back from the answer's start Git checkpoint (the user's click only; it asks first).
            let restorable = turn.status.isEmpty && turn.backupPath.map { FileManager.default.fileExists(atPath: $0) } == true
            if restorable || !TurnDiffMenu.comparable(turn.id, diffTurns).isEmpty {
                Menu {
                    TurnDiffMenu.compareItems(turn.id, diffTurns, navigation: discussion.navigation)
                    if restorable {
                        Button(L("이 답 이전으로 파일 되돌리기…", "Restore files to before this turn…")) { discussion.restoreFilesBeforeTurn(turn) }
                            .disabled(busy)
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help(L("이 답의 메뉴", "This turn's menu"))
            }
            if let tasks = turn.tasks {
                DisclosureGroup(L("작업 \(tasks.filter { $0.state == "done" }.count)/\(tasks.count) 완료 · 진행 \(tasks.filter { $0.state == "running" }.count)", "Tasks \(tasks.filter { $0.state == "done" }.count)/\(tasks.count) complete · \(tasks.filter { $0.state == "running" }.count) running")) {
                ForEach(tasks) { task in
                    HStack(alignment: .top) {
                        Image(systemName: task.state == "done" ? "checkmark.circle" : task.state == "running" ? "clock" : "circle")
                        VStack(alignment: .leading) {
                            Text(task.title).font(.callout).lineLimit(3)
                            Text((accountLabels[task.accountID] ?? task.accountID) + " · " + task.state).font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        if let path = task.output { Button(L("결과 열기", "Open result")) { openArtifact(path) } }
                    }
                }
            }
            }
            if let file = turn.artifact { Button(L("최종 결과물 열기", "Open final deliverable")) { openArtifact(file) } }
            if let options = turn.voteOptions {
                VoteResultView(options: options, votes: turn.votes)
            }
            if turn.mode == 0, let route = turn.routeChoice, let note = turn.routeNote {
                // Project chat with members: how the app answered this message, and the other ways for the newest one.
                HStack(spacing: 8) {
                    Label(note, systemImage: route.icon)
                        .font(.system(size: 11)).foregroundColor(.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                    if let meeting = turn.meetingRoom {
                        // The meeting's own chat (on this Mac only).
                        if discussion.conversations.contains(where: { $0.id == meeting }) {
                            Button(L("회의 과정 보기", "Show the meeting")) { discussion.open(meeting) }
                                .buttonStyle(.link).font(.system(size: 11))
                            if turn.final != nil {
                                Button(L("Space로 만들기", "Make a Space")) { discussion.makeSpace(from: turn, in: discussion.currentID) }
                                    .buttonStyle(.link).font(.system(size: 11))
                                    .help(L("회의 결론·합의·이견·결정할 것으로 새 결정 로그 Space를 만들어요", "Makes a new decision log Space from the meeting's conclusion, agreements, disagreements and open decisions"))
                            }
                        } else {
                            Text(L("회의 기록은 다른 Mac에 있어요", "The meeting record is on another Mac")).font(.system(size: 11)).foregroundColor(.secondary)
                        }
                    } else if last && !busy && (turn.final != nil || turn.error != nil) && !CoordinatorDock.shown(discussion.current) {
                        // A coordinator's turn is always one AI planning: asking the others or running it as work does not apply.
                        if route == .one {
                            Button(L("다른 AI 의견도 듣기", "Ask the others too")) { discussion.rerun(turn, as: .all) }
                                .buttonStyle(.link).font(.system(size: 11))
                                .help(L("같은 메시지를 다시 보내 모든 AI가 읽기만 하고 답해요.", "Sends the same message again: every AI answers, read only."))
                        }
                        if route == .work {
                            Button(L("의견으로 다시", "Ask for opinions")) { discussion.rerun(turn, as: .all) }
                                .buttonStyle(.link).font(.system(size: 11))
                                .help((turn.workspaceChanges ?? []).isEmpty
                                      ? L("같은 메시지를 의견 모드로 다시 보내요. 모두 읽기만 하고 답해요.", "Sends the same message again for opinions: everyone answers, read only.")
                                      : L("같은 메시지를 의견 모드로 다시 보내요. 이번 답에서 바뀐 파일은 그대로 남아요.", "Sends the same message again for opinions. Files this answer changed stay changed."))
                        } else {
                            Button(L("작업으로 다시", "Run as work")) { discussion.rerun(turn, as: .work) }
                                .buttonStyle(.link).font(.system(size: 11))
                                .help(L("같은 메시지를 작업 모드로 다시 보내요. 담당 AI가 작업하고 다른 AI가 검수해요.", "Sends the same message again as work: the lead works and the others review."))
                        }
                    }
                }
            }
            if turn.mode == 0, let note = turn.orderNote {
                Label(note, systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11)).foregroundColor(.orange)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Color.orange.opacity(0.10), in: Capsule())
            }
            if turn.mode == 0, let order = turn.answerOrder, order.count > 1, let digest = turn.digest {
                // Views summed up (Route.swift, OpinionDigest): the summary first, the answers folded under it.
                DigestedAnswers(turn: turn, order: order, digest: digest, discussion: discussion, highlight: highlight, answeredTime: answeredTime)
            } else if turn.mode == 0, let order = turn.answerOrder, order.count > 1 {
                // Several AIs answered at once: side by side (or one under the other), each reply as it is written.
                ParallelAnswers(discussion: discussion, turn: turn, order: order, highlight: highlight, answeredTime: answeredTime, reload: discussion.pictureReload(turn.id))
            } else if turn.mode == 0, let final = turn.final {
                // Plain chat: the answer reads like the desktop apps, without a card, under who wrote it.
                VStack(alignment: .leading, spacing: 8) {
                    if let by = turn.finalBy {
                        HStack(spacing: 6) {
                            Circle().fill(Account.Provider.of(speaker: by)?.color ?? .secondary).frame(width: 7, height: 7)
                            Self.named(Text(by).font(.system(size: 12, weight: .medium)).foregroundColor(.secondary), model: turn.finalModel)
                        }
                        .aiColorMenu(Account.Provider.of(speaker: by))
                    }
                    AnswerQuotes(lines: questions, discussion: discussion, turn: turn.id)
                    let pictures = Self.finalPictures(turn, final: final)
                    MarkdownText(text: final, size: 15, highlight: highlight, pictures: pictures, reload: discussion.pictureReload(turn.id))
                        .font(.system(size: 15))
                        .lineSpacing(5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !pictures.isEmpty { PictureList(images: pictures, text: final, size: 180) }
                    HStack(spacing: 6) {
                        CopyButton(text: final, key: "final-\(turn.id)")
                        if let answeredTime { timeText(answeredTime) }
                        ReplyButton()
                        if let stats = turn.finalStats { Self.statsText(stats) }
                    }
                }
                .replyable(turn, "final", discussion)
            } else if let final = turn.final {
                VStack(alignment: .leading, spacing: 6) {
                    AnswerQuotes(lines: questions, discussion: discussion, turn: turn.id)
                    let pictures = Self.finalPictures(turn, final: final)
                    MarkdownText(text: final, highlight: highlight, pictures: pictures, reload: discussion.pictureReload(turn.id))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !pictures.isEmpty { PictureList(images: pictures, text: final, size: 180) }
                    HStack(spacing: 6) {
                        if let by = turn.finalBy {
                            (Text(turn.mode == 0 ? L("답: ", "Answered by: ") : L("정리: ", "Final answer by: ")).foregroundColor(.secondary)
                             + Self.named(Text(by).bold().foregroundColor(Account.Provider.of(speaker: by)?.color ?? .secondary), model: turn.finalModel))
                                .font(.caption)
                                .aiColorMenu(Account.Provider.of(speaker: by))
                        }
                        CopyButton(text: final, key: "final-\(turn.id)")
                        if let answeredTime { timeText(answeredTime) }
                        ReplyButton()
                    }
                }
                .replyable(turn, "final", discussion)
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .cornerRadius(10)
            }
            if turn.mode == 0 { RememberedLine(turnID: turn.id) }
            KnowledgeCandidateLine(chatID: discussion.currentID, turnID: turn.id)
            if SkillLink.asksToEdit(turn.question) {
                SkillChangedLine(turnID: turn.id, project: discussion.linkedProject(discussion.currentID).map(SidebarProjects.key))
            }
            if let project = discussion.linkedProject(discussion.currentID).map(SidebarProjects.key) { ProjectRememberedLine(turnID: turn.id, project: project) }
            if let note = turn.spaceDraft { SpaceDraftCard(note: note, turn: turn, discussion: discussion, busy: busy) }
            if turn.mode == 0, let choice = turn.busyChoice { BusyChoiceCard(choice: choice, turn: turn, discussion: discussion) }
            if let edits = turn.spaceEdits, !edits.isEmpty { SpaceEditsView(notes: edits, discussion: discussion) }
            ForEach(turn.mode == 0 && (turn.answerOrder?.count ?? 0) < 2 ? (turn.moreAnswers ?? []) : []) { answer in
                // A second (third…) AI called with @, which answered at the same time without seeing the others.
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Circle().fill(Account.Provider.of(speaker: answer.speaker)?.color ?? .secondary).frame(width: 7, height: 7)
                        Self.named(Text(answer.speaker).font(.system(size: 12, weight: .medium)).foregroundColor(.secondary), model: answer.failed ? nil : answer.model)
                    }
                    .aiColorMenu(Account.Provider.of(speaker: answer.speaker))
                    Group {
                        if answer.failed { Text(answer.text) } else { MarkdownText(text: answer.text, size: 15, highlight: highlight, pictures: answer.images ?? [], reload: discussion.pictureReload(turn.id)) }
                    }
                        .font(.system(size: 15)).lineSpacing(5)
                        .foregroundColor(answer.failed ? .red : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let images = answer.images, !images.isEmpty { PictureList(images: images, text: answer.failed ? "" : answer.text, size: 180) }
                    if !answer.failed {
                        HStack(spacing: 6) {
                            CopyButton(text: answer.text, key: "answer-\(answer.id)")
                            ReplyButton()
                            if let stats = answer.stats { Self.statsText(stats) }
                        }
                    }
                }
                .replyable(turn, answer.id.uuidString, discussion)
                .padding(.top, 6)
            }
            if turn.mode == 0, let partial = turn.partial, !partial.isEmpty {
                // The reply as it is being written.
                VStack(alignment: .leading, spacing: 8) {
                    if let by = turn.partialBy {
                        HStack(spacing: 6) {
                            Circle().fill(Account.Provider.of(speaker: by)?.color ?? .secondary).frame(width: 7, height: 7)
                            Text(by).font(.system(size: 12, weight: .medium)).foregroundColor(.secondary)
                        }
                        .aiColorMenu(Account.Provider.of(speaker: by))
                    }
                    AnswerQuotes(lines: questions, discussion: discussion, turn: turn.id)
                    MarkdownText(text: partial, size: 15, writing: true)
                        .font(.system(size: 15))
                        .lineSpacing(5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if turn.mode == 0, let notes = turn.peerNotes, !notes.isEmpty {
                // Opinions the AI asked for and reviews of the work, one line each (click for the full text); with
                // collaboration "on its own" (Settings → Chat) folded into one line.
                if turn.peerFolded == true {
                    DisclosureGroup(L("AI끼리 협업 \(notes.count)건", "AIs worked together: \(notes.count)")) { peerCards(notes) }
                        .font(.callout)
                } else {
                    peerCards(notes)
                }
            }
            if turn.mode == 0, turn.status.isEmpty, let log = turn.projectLog, !log.isEmpty {
                DisclosureGroup(L("작업 기록 \(log.count)개", "\(log.count) project steps")) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(log.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .font(.callout)
            }
            if turn.mode == 0, let log = turn.macLog, !log.isEmpty {
                DisclosureGroup(L("맥 조작 \(log.count)개", "\(log.count) Mac actions")) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(log.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .font(.callout)
            }
            if turn.mode == 0, let changes = turn.workspaceChanges {
                let saved = FilesChip.saved(changes, folder: chatFolder)
                if !saved.isEmpty { FilesChip(count: saved.count) { discussion.openTab(.files) } }
                changesView(changes, title: L("이 대화 폴더의 파일 \(changes.count)개", "\(changes.count) files in this chat's folder"))
                    .font(.callout)
            }
            if turn.mode != 0, let note = turn.orderNote {
                Text(localizedNotice(note)).font(.caption).foregroundColor(.secondary)
            }
            if !turn.entries.isEmpty {
                if turn.entries.contains(where: { openEntries.contains($0.id) }) { entriesView }
                else if turn.modeVersion == 2 && turn.mode == 3 {
                    DisclosureGroup(L("작업 발언 보기 (\(turn.entries.count))", "View task messages (\(turn.entries.count))")) { entriesView }
                } else if turn.modeVersion == 2 || (turn.mode ?? 1) >= 2 {
                    entriesView
                } else {
                    DisclosureGroup(L("AI들의 대화 보기 (\(turn.entries.count))", "View AI discussion (\(turn.entries.count))")) {
                        entriesView
                    }
                    .font(.callout)
                }
            }
        }
    }

    private func timeText(_ time: String) -> some View {
        Text(time).font(.system(size: 11)).foregroundColor(.secondary)
    }
    // A local model's speed under its reply ("24.0 tok/s · first word 1.8 s"); the rest on hover.
    static func statsText(_ stats: AnswerStats) -> some View {
        Text(verbatim: stats.line).font(.system(size: 11)).foregroundColor(.secondary.opacity(0.8)).help(stats.details)
    }

    private func attachedImages(_ images: [ChatImage]) -> some View {
        HStack(spacing: 8) {
            ForEach(images) { item in
                Button(action: { PhotoViewer.shared.show(item) }) {
                    AttachmentThumbnail(item: item, size: 120)
                }
                .buttonStyle(.plainHit)
                .help(item.name)
                .contextMenu { PhotoViewer.menu(item) }
                .accessibilityLabel(L("첨부 이미지 열기: ", "Open attached image: ") + item.name)
            }
        }
    }

    // Files an answer created or changed, each with Open and Finder.
    private func changesView(_ changes: [WorkspaceChange], title: String) -> some View {
        DisclosureGroup {
            ForEach(changes) { change in
                HStack {
                    Text(change.kind + " · " + change.path).font(.caption).textSelection(.enabled)
                    if change.kind.hasPrefix("cloud-") {
                        // Only in the cloud before the answer, so not in the backup.
                        Text(L("되돌리기 안 됨 · 클라우드 버전 기록으로 복구", "Not undoable · restore from the cloud's version history"))
                            .font(.caption).foregroundColor(.orange)
                            .help(L("이 파일은 답하기 전에 클라우드에만 있어서 백업하지 않았어요. Google Drive는 버전 기록과 휴지통(30일), iCloud는 최근 삭제된 항목(30일)에서 되찾을 수 있어요.",
                                    "This file was only in the cloud before the answer, so it was not backed up. Google Drive keeps versions and a trash (30 days); iCloud keeps Recently Deleted (30 days)."))
                    }
                    Spacer()
                    if !change.kind.hasSuffix("deleted") { Button(L("파일 열기", "Open file")) { openArtifact(change.path) } }
                    Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: change.path)]) }
                }
            }
        } label: {
            HStack {
                Text(title)
                TurnDiffMenu(turn: turn.id, navigation: discussion.navigation, turns: diffTurns)
            }
        }
    }

    private func peerCards(_ notes: [ChatTurn.Entry]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(notes) { entry in
                EntryRow(entry: entry,
                         isOpen: Binding(get: { openEntries.contains(entry.id) },
                                         set: { if $0 { discussion.navigation.openEntries.insert(entry.id) } else { discussion.navigation.openEntries.remove(entry.id) } }),
                         label: entry.speaker)
                // A meeting the AI convened (convene_meeting): its result went to that AI; the speeches are in its own chat.
                if let meeting = entry.meeting, discussion.conversations.contains(where: { $0.id == meeting }) {
                    Button(L("회의 과정 보기", "Show the meeting")) { discussion.open(meeting) }
                        .buttonStyle(.link).font(.system(size: 11))
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    }

    // Entries are appended as each AI finishes; preserve that arrival order on screen.
    // Each shows one short line; clicking it opens the full reply (and the moderator's focus).
    private var entriesView: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(turn.entries) { entry in
                EntryRow(entry: entry,
                         isOpen: Binding(get: { openEntries.contains(entry.id) },
                                         set: { if $0 { discussion.navigation.openEntries.insert(entry.id) } else { discussion.navigation.openEntries.remove(entry.id) } }),
                         label: (turn.modeVersion == 2 || (turn.mode ?? 1) >= 2) ? entry.speaker : "\(entry.round == 1 ? L("각자 답", "Initial answer") : L("검토 후", "After review")) · \(entry.speaker)")
                    .replyable(turn, entry.id.uuidString, discussion)
            }
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // The final answer's own pictures, plus named team pictures using localized [Picture N] markers.
    // Keep the exact runtime ID after the speaker; empty means checked but unavailable, nil is a legacy reply.
    static func named(_ name: Text, model: String?) -> Text {
        guard let model else { return name }
        // "gpt-6.1-sol · high": the thinking level it was given (Discussion.notingEffort).
        var title = model.isEmpty ? L("모델 확인 불가", "Model unavailable") : model
        if let mark = model.range(of: Discussion.effortMark, options: .backwards) {
            let level = String(model[mark.upperBound...])
            let word = ["low": L("생각 낮음", "low effort"), "medium": L("생각 중간", "medium effort"), "high": L("생각 높음", "high effort"),
                        "xhigh": L("생각 아주 높음", "extra high effort"), "max": L("생각 최대", "max effort"), "ultra": L("생각 울트라", "ultra effort")][level] ?? level
            title = String(model[..<mark.lowerBound]) + Discussion.effortMark + word
        }
        let tag = Text(verbatim: " · " + title).font(.system(size: 10.5)).foregroundColor(.secondary.opacity(0.7))
        return Text("\(name)\(tag)")
    }

    static func finalPictures(_ turn: ChatTurn, final: String) -> [ChatImage] { ChatMarkdown.finalPictures(turn, final: final) }

}
