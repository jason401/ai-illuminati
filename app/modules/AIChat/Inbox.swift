import AppKit
import SwiftUI
import CryptoKit
import AILocalization
import AIProjects

// One explicit request from the AI writing the reply. It goes before any other hidden reply metadata.
enum ChatInputRequest {
    private static let opening = "<needs-you>", closing = "</needs-you>"
    static let rule = """

        [Inbox]
        If progress requires a specific answer, decision or action that only the user can provide, explain it in your reply.
        Then add one plain-text line at the end, before other hidden metadata, in this format:
        <needs-you>the exact request in the user's language</needs-you>
        Keep it under 300 characters. Use this only when blocked on the user. Omit it for optional follow-ups,
        ordinary status reports, or approvals and TODO questions already handled by the app.
        If a missing permission blocks your work (sandbox, network, installs, files outside your folders), do not stop:
        run the command with run_outside_sandbox, or ask with ask_user, when you have those tools; they wait for the user's card.
        Work that may take over 45 minutes (a simulation sweep): start it with job_start, which keeps running after your answer.
        """

    // Split the trailing line out of the visible reply, including while it is still streaming.
    static func extract(_ text: String) -> (reply: String, request: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lineStart = trimmed.lastIndex(where: \.isNewline).map { trimmed.index(after: $0) } ?? trimmed.startIndex
        let line = trimmed[lineStart...].trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix(opening) || (line.hasPrefix("<needs") && opening.hasPrefix(line)) else { return (text, nil) }
        let reply = trimmed[..<lineStart].trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix(opening), line.hasSuffix(closing) else { return (reply, nil) }
        let body = line.dropFirst(opening.count).dropLast(closing.count).trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty, body.count <= 300, !body.contains(opening), !body.contains(closing) else { return (reply, nil) }
        return (reply.isEmpty ? body : reply, body)
    }

    // Several AIs answering one message at once: each one's request on its own line, with its name.
    static func merge(_ sofar: String?, _ request: String?, by name: String) -> String? {
        guard let request else { return sofar }
        let line = name + ": " + request
        return sofar.map { $0 + "\n" + line } ?? line
    }

    static func pending(in chat: Conversation) -> (text: String, at: Date)? {
        guard chat.meetingOf == nil, chat.subOf == nil, let turn = chat.turns.last,
              let text = turn.inputRequest, let at = turn.answeredAt else { return nil }
        return (text, at)
    }

    // What was taken out of the inbox by hand, so Undo (the Mac's notice, the phone's toast) can put it back: room → the
    // turn and its text. In memory only; Undo after a restart has nothing to bring back.
    static var dismissed: [UUID: (turn: UUID, text: String)] = [:]
}

// The inbox follows actions still waiting for the user. Opening a chat only changes its read state.
// A knowledge review's change to a 🔒 skill or the user's own fact (KnowledgeApproval) waits here for Apply or Reject.
// The rest wait on the user without an answer box: an approval that ran out of time (Ask again), a split stopped with
// its main room or by a restart (Continue / Discard), a chat whose answer failed and was not read yet (Try again; it
// leaves Unread for here), a background job that failed after the answer, an outside MCP server that wants its sign-in.
// A paper project's [해석] sentences wait for Approve or Reject, one row per paper (PaperInbox). A copy the app did not
// merge by itself (CopyAutoMerge) waits for Merge, with the reason.
enum InboxCheck: Identifiable {
    case todo(TodoItem), request(room: UUID, name: String, text: String, at: Date), knowledge(KnowledgeApproval)
    case expired(ProjectApproval), split(Split), failed(room: UUID, name: String, text: String, at: Date)
    case job(room: UUID, turn: UUID, name: String, text: String, at: Date), login(InboxLogin), memoryKind(ProjectMemoryKindChange)
    case interpretation(PaperInbox.Paper), copy(CopyWaiting)
    var id: UUID {
        switch self {
        case .todo(let t): return t.id
        case .request(let room, _, _, _), .failed(let room, _, _, _): return room
        case .knowledge(let k): return k.id
        case .expired(let r): return r.id
        case .split(let s): return Inbox.splitID(s)
        case .job(_, let turn, _, _, _): return turn
        case .login(let l): return l.id
        case .memoryKind(let k): return k.id
        case .interpretation(let p): return p.id
        case .copy(let c): return c.id
        }
    }
    var at: Date {
        switch self {
        case .todo(let t): return t.stateSince ?? t.updatedAt
        case .request(_, _, _, let at), .failed(_, _, _, let at), .job(_, _, _, _, let at): return at
        case .knowledge(let k): return k.at
        case .expired(let r): return r.deadline ?? r.created
        case .split(let s): return s.parts.compactMap(\.finished).max() ?? s.created
        case .login(let l): return l.at
        case .memoryKind(let k): return k.at
        case .interpretation(let p): return p.since
        case .copy(let c): return c.at
        }
    }
}

// An outside MCP server stopped because it wants its sign-in again (Integrations knows; the App hands them here), or an
// AI account's login expired (account: its id; server: its name as the lists show it), or a server the user should add
// again (note: what to do; the user may take it out).
public struct InboxLogin: Equatable {
    public let server: String
    public let oauth: Bool        // a browser sign-in (false: an API key under Edit)
    public let at: Date
    public let account: String?
    public let note: String?
    public init(server: String, oauth: Bool, at: Date, account: String? = nil, note: String? = nil) {
        self.server = server; self.oauth = oauth; self.at = at; self.account = account; self.note = note
    }
    var id: UUID { Inbox.uuid(account.map { "login.account." + $0 } ?? (note != nil ? "login.note." : "login.") + server) }
}
public final class InboxOutside: ObservableObject {
    public static let shared = InboxOutside()
    @Published public var logins: [InboxLogin] = []
    @Published public var accounts: [InboxLogin] = []      // AI accounts that need a sign-in
    public var signIn: ((String) -> Void)?     // opens the server's sign-in (the Mac's browser)
    public var signInAccount: ((String) -> Void)?   // the account's login (Terminal and the Mac's browser)
    public var dismissAccount: ((String) -> Void)?  // out of the inbox until it signs out again
    public var dismissNote: ((String) -> Void)?     // a server's note, by server name: out for good
    var all: [InboxLogin] { accounts + logins }
}

struct Inbox {
    var blocked: [BlockedItem] = []
    var check: [InboxCheck] = []
    var isEmpty: Bool { blocked.isEmpty && check.isEmpty }
    var ids: Set<UUID> { Set(blocked.map(\.id) + check.map(\.id)) }

    static func make(requests: [ProjectApproval], todos: TodoData, conversations: [Conversation], running: Set<UUID>,
                     knowledge: [KnowledgeApproval] = [], expired: [ProjectApproval] = [], splits: [Split] = [],
                     unread: [UUID: Date] = [:], logins: [InboxLogin] = [], kinds: [ProjectMemoryKindChange] = [],
                     papers: [PaperInbox.Paper] = [], names: [String: String] = [:], copies: [CopyWaiting] = []) -> Inbox {
        let todoRooms = Set(todos.items.compactMap(\.room))
        var chatChecks: [InboxCheck] = []
        for chat in conversations where !running.contains(chat.id) && !todoRooms.contains(chat.id) {
            let name = SidebarChatName.of(chat, inFolder: false, todo: todos, names: names)
            if let pending = ChatInputRequest.pending(in: chat) {
                chatChecks.append(.request(room: chat.id, name: name, text: pending.text, at: pending.at))
            } else if let failure = failure(chat, unread: unread) {
                chatChecks.append(.failed(room: chat.id, name: name, text: failure.text, at: failure.at))
            }
            if chat.meetingOf == nil, let turn = chat.turns.last, let lines = turn.jobFailures, !lines.isEmpty {
                chatChecks.append(.job(room: chat.id, turn: turn.id, name: name, text: lines.joined(separator: "\n"), at: turn.answeredAt ?? chat.updatedAt))
            }
        }
        // A deleted chat leaves its splits on disk (recoverSplits skips them too): only a chat still here is shown.
        let stopped = splits.filter { split in split.stopped && conversations.contains { $0.id == split.room } }.map(InboxCheck.split)
        let check = todos.items.filter { $0.state == .review }.map(InboxCheck.todo) + chatChecks + knowledge.map(InboxCheck.knowledge)
            + expired.map(InboxCheck.expired) + stopped + logins.map(InboxCheck.login) + kinds.map(InboxCheck.memoryKind)
            + papers.filter { !$0.items.isEmpty }.map(InboxCheck.interpretation) + copies.map(InboxCheck.copy)
        return Inbox(blocked: BlockedItem.all(requests: requests, todos: todos),
                     check: check.sorted { $0.at != $1.at ? $0.at > $1.at : $0.id.uuidString < $1.id.uuidString })
    }

    // Everything the chat window knows, for the panel, the sidebar's bell, the phone and the notifications.
    static func of(_ d: Discussion) -> Inbox {
        let center = ProjectCenter.shared
        return make(requests: center.requests, todos: TodoStore.shared.snapshot, conversations: d.conversations, running: d.runningRooms,
                    knowledge: KnowledgeInbox.shared.items, expired: center.expired, splits: d.splitRecords.values.flatMap { $0 },
                    unread: d.unreadRooms, logins: InboxOutside.shared.all, kinds: KnowledgeInbox.shared.kinds, papers: PaperInbox.shared.papers,
                    names: ProjectInfoStore.shared.names, copies: d.isHost ? d.openRooms.merges.waiting() : [])
    }

    // A chat whose last answer failed (an error, or every reply failed) and that was not read since: here instead of
    // Unread, until it is opened, tried again or taken out. Not a meeting's or a sub-room's hidden chat (their main room
    // tells), nor a chat with a request waiting (that row says it).
    static func failure(_ chat: Conversation, unread: [UUID: Date]) -> (text: String, at: Date)? {
        guard let at = unread[chat.id], chat.meetingOf == nil, chat.subOf == nil, ChatInputRequest.pending(in: chat) == nil,
              let turn = chat.turns.last else { return nil }
        let replies = turn.entries + (turn.moreAnswers ?? [])
        guard turn.error != nil || (turn.final == nil && !replies.isEmpty && replies.allSatisfy(\.failed)) else { return nil }
        return (line(turn.error ?? replies.last?.text) ?? L("답하지 못했어요", "No answer"), at)
    }

    // A stable id for an item that has none of its own (a split, a server).
    static func uuid(_ text: String) -> UUID {
        var bytes = Array(Insecure.MD5.hash(data: Data(text.utf8)))
        bytes[6] = (bytes[6] & 0x0F) | 0x30; bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
    static func splitID(_ split: Split) -> UUID { uuid("split." + split.room.uuidString + "." + split.id) }

    // The TODO's project as the sidebar names it, else its list's title.
    static func projectName(_ item: TodoItem, todos: TodoData, names: [String: String]) -> String {
        guard let list = todos.lists.first(where: { $0.id == item.listID }) else { return "TODO" }
        return list.project.map(SidebarProjects.key).flatMap { names[$0] } ?? list.title
    }

    // One line of an answer or a TODO's text.
    static func line(_ text: String?) -> String? {
        let first = (text ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return first.map { String($0.prefix(160)) }
    }
}

// Which approvals show their whole detail in the inbox (kept while the panel closes; the ids leave with the requests).
// (An ObservableObject: this Mac's Command Line Tools cannot build SwiftUI's @State macro.)
final class InboxDetails: ObservableObject {
    static let shared = InboxDetails()
    @Published var open: Set<UUID> = []
    @Published var failed: [UUID: String] = [:]   // why Apply or Reject did nothing (the item stays)
    @Published var notice: String?                // a review's change that closed without applying (changed since)
    @Published var undo: (room: UUID, name: String)?   // the request just taken out by hand, until Undo or the next one
    @Published var merged: MergedNote?            // the copy just merged from a card: "Merged into main · sha · Undo", until closed or the next
}

// The inbox, a tab of the chat window's right panel (RightPanel.swift), opened by the bell in the sidebar. A panel,
// not a popover: one keeps what was typed when the user clicks elsewhere. Clicking an item opens where it is; each item
// can also be handled here with the calls its own card makes: Allow/Deny (ProjectCenter.decide)
// and a TODO's answer or result box (the board's TodoCard, through ChatApp.screens.inboxCard, with the same draft).
// An outside MCP tool keeps its macOS notification as the way to answer: its row only counts down.
struct InboxPanel: View {
    @ObservedObject var discussion: Discussion
    @ObservedObject private var center = ProjectCenter.shared
    @ObservedObject private var todos = TodoStore.shared
    @ObservedObject private var projectInfo = ProjectInfoStore.shared
    @ObservedObject private var details = InboxDetails.shared
    @ObservedObject private var knowledge = KnowledgeInbox.shared
    @ObservedObject private var outside = InboxOutside.shared
    @ObservedObject private var paperInbox = PaperInbox.shared

    var body: some View {
        let inbox = Inbox.of(discussion)
        // Seconds count down only while an outside MCP tool waits (60 seconds); minutes otherwise.
        let seconds = inbox.blocked.contains { if case .approval(let r) = $0 { return r.alwaysAllow != nil }; return false }
        // Its tab in the right panel carries the title and ×.
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 8)
            if let notice = details.notice {
                Text(notice).font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.bottom, 4).onTapGesture { details.notice = nil }
            }
            if let undo = details.undo {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(L("'\(undo.name)' 요청을 뺐어요", "Took '\(undo.name)' out")).lineLimit(1).truncationMode(.middle).foregroundColor(.secondary)
                    Spacer(minLength: 4)
                    Button(L("되돌리기", "Undo")) { restore(undo.room) }.buttonStyle(.plainHit).foregroundColor(.accentColor)
                    Button(action: { details.undo = nil }) { Image(systemName: "xmark").font(.system(size: 9)) }
                        .buttonStyle(.plainHit).foregroundColor(.secondary).help(L("닫기", "Close"))
                }
                .font(.system(size: 11)).padding(.horizontal, 14).padding(.bottom, 4)
            }
            if let merged = details.merged {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(L("main에 합쳤어요 · ", "Merged into main · ") + merged.sha.prefix(7)).lineLimit(1).truncationMode(.middle).foregroundColor(.secondary)
                        .help(merged.name)
                    Spacer(minLength: 4)
                    Button(L("되돌리기", "Undo")) {
                        discussion.openRooms.merges.undo(merged.source, merge: merged.sha) { why in
                            if let why { details.notice = why } else { details.merged = nil }
                        }
                    }.buttonStyle(.plainHit).foregroundColor(.accentColor)
                    Button(action: { details.merged = nil }) { Image(systemName: "xmark").font(.system(size: 9)) }
                        .buttonStyle(.plainHit).foregroundColor(.secondary).help(L("닫기", "Close"))
                }
                .font(.system(size: 11)).padding(.horizontal, 14).padding(.bottom, 4)
            }
            if inbox.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.circle").font(.system(size: 22)).foregroundColor(.secondary)
                    Text(L("지금 처리할 일이 없어요", "Nothing waits on you")).font(.system(size: 12)).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    TimelineView(.periodic(from: .now, by: seconds ? 1 : 15)) { context in
                        VStack(alignment: .leading, spacing: 2) {
                            if !inbox.blocked.isEmpty {
                                header(L("막힘", "Blocked"), color: .red, count: inbox.blocked.count)
                                ForEach(inbox.blocked) { blockedRow($0, now: context.date) }
                            }
                            if !inbox.check.isEmpty {
                                header(L("응답·검토 필요", "Reply or review"), color: .yellow, count: inbox.check.count)
                                ForEach(inbox.check) { checkRow($0) }
                            }
                        }
                        .padding(.horizontal, 8).padding(.bottom, 12)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func header(_ title: String, color: Color, count: Int) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
            Text("\(count)").font(.system(size: 11).monospacedDigit()).foregroundColor(.secondary)
            Spacer()
        }
        .padding(.horizontal, 6).padding(.top, 12).padding(.bottom, 2)
    }

    @ViewBuilder private func blockedRow(_ item: BlockedItem, now: Date) -> some View {
        switch item {
        case .approval(let request) where request.alwaysAllow != nil:
            // An outside MCP tool has no chat to open: the app's approval window, where its details and buttons are.
            row(request.id, .red, name: L("외부 도구 허가", "Outside tool approval"), line: request.title, time: ApprovalBanner.approvalLeft(request, now: now),
                help: L("허가 창 열기", "Open the approval window")) { ChatApp.screens.approvals() }
        case .approval(let request):
            let home = discussion.approvalHome(request.room)
            VStack(alignment: .leading, spacing: 0) {
                row(request.id, .red, name: chatName(home), line: L("허가 · ", "Approval · ") + request.title,
                    time: request.deadline == nil ? nil : ApprovalBanner.approvalLeft(request, now: now),
                    help: L("허가를 기다리는 방 열기", "Open the chat waiting for approval")) { discussion.open(home) }
                approvalBox(request)
            }
        case .todo(let todo):
            let due = TodoScheduler.shared?.standingIn.contains(todo.id) == true ? L("다른 AI가 대신 답하는 중", "Another AI is answering")
                : ApprovalBanner.todoDue(todo, data: todos.snapshot, discussion: discussion).map { ApprovalBanner.todoLeft($0, now: now) }
            row(todo.id, .red, name: Inbox.projectName(todo, todos: todos.snapshot, names: projectInfo.names),
                line: (todo.isParked ? L("TODO 결정 필요 · 보류됨 · ", "TODO needs you · parked · ") : L("TODO 결정 필요 · ", "TODO needs you · ")) + todo.title,
                time: due, help: Inbox.line(todo.question?.reason) ?? todo.title) { discussion.openTodo(todo) }
            todoBox(todo)
        }
    }

    // What the request does (the detail its card and the approval window show), then Deny / Allow: allowed only where it is read.
    private func approvalBox(_ request: ProjectApproval) -> some View {
        let open = details.open.contains(request.id)
        return VStack(alignment: .leading, spacing: 6) {
            if !request.detail.isEmpty {
                Text(request.detail).font(.system(size: 10, design: .monospaced)).foregroundColor(.secondary).textSelection(.enabled)
                    .lineLimit(open ? nil : 4).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            }
            HStack(spacing: 8) {
                // Whenever there is a detail: in the panel's width even one line can wrap past four, and Allow comes after reading it whole.
                if !request.detail.isEmpty {
                    Button(open ? L("접기", "Less") : L("자세히", "Details")) {
                        if open { details.open.remove(request.id) } else { details.open.insert(request.id) }
                    }
                    .buttonStyle(.plainHit).foregroundColor(.accentColor).frame(minHeight: 22)
                }
                Spacer()
                Button(request.denyLabel ?? L("거절", "Deny")) { center.decide(request.id, allow: false) }
                Button(request.allowLabel ?? L("허용", "Allow")) { center.decide(request.id, allow: true) }.buttonStyle(.borderedProminent)
            }
            .font(.system(size: 12)).controlSize(.small)
            // The panel has no room for them in the same row.
            if !request.scopes.isEmpty {
                HStack(spacing: 8) { Spacer(); ApprovalScopeButtons(request: request) }.font(.system(size: 12)).controlSize(.small)
            }
        }
        .padding(.leading, 23).padding(.trailing, 8).padding(.bottom, 8)
    }

    // A TODO's question (answer box, Your call, Answer and go on) or result (Request changes, Done): the board's own card.
    private func todoBox(_ todo: TodoItem) -> some View {
        ChatApp.screens.inboxCard(todo, discussion).padding(.leading, 23).padding(.trailing, 8).padding(.bottom, 8)
    }

    @ViewBuilder private func checkRow(_ item: InboxCheck) -> some View {
        switch item {
        case .todo(let todo):
            row(todo.id, .yellow, name: Inbox.projectName(todo, todos: todos.snapshot, names: projectInfo.names), line: L("TODO 결과 확인 · ", "TODO result · ") + todo.title,
                time: nil, help: Inbox.line(todo.result) ?? todo.title) { discussion.openTodo(todo) }
                .contextMenu {
                    Button(L("채팅 열기", "Open chat")) { discussion.openTodo(todo) }
                    Button(L("완료로 표시", "Mark as done")) { todos.accept(todo.id) }   // the result box's Done
                }
            todoBox(todo)
        case .request(let room, let name, let text, _):
            // The only row that may leave without an answer: approvals, TODO decisions and Apply/Reject keep their buttons.
            row(room, .yellow, name: name, line: text, time: nil, help: text, dismiss: { dismiss(room, name: name) }) { discussion.open(room) }
                .contextMenu {
                    Button(L("채팅 열기", "Open chat")) { discussion.open(room) }
                    Button(L("알림함에서 빼기", "Remove from inbox")) { dismiss(room, name: name) }
                }
        case .knowledge(let change):
            VStack(alignment: .leading, spacing: 0) {
                row(change.id, .yellow, name: change.title, line: change.reason, time: nil, help: change.reason, open: nil)
                knowledgeBox(change)
            }
        case .memoryKind(let change):
            let title = ProjectMemoryKindApproval.title(change, names: projectInfo.names), reason = ProjectMemoryKindApproval.reason(change)
            VStack(alignment: .leading, spacing: 0) {
                row(change.id, .yellow, name: title, line: reason, time: nil, help: reason, open: nil)
                diffBox(change.id, ProjectMemoryKindApproval.diff(change)) { apply in
                    details.notice = nil
                    notice(title, ProjectMemoryKindApproval.decide(change, apply: apply), id: change.id)
                }
            }
        case .interpretation(let paper):
            let line = PaperInbox.line(paper), chat = discussion.conversations.contains { $0.id == paper.room }
            VStack(alignment: .leading, spacing: 0) {
                row(paper.id, .yellow, name: paper.name, line: line, time: nil,
                    help: L("저자가 승인해야 하는 해석 문장이에요. 거절하면 AI가 다음 답에서 고쳐 써요.", "Interpretation sentences wait for the author. Rejected ones are rewritten by the AI in its next answer."),
                    open: chat ? { discussion.open(paper.room) } : nil)
                if let item = paper.items.first { interpretationBox(item) }
            }
        case .expired(let request):
            let home = discussion.approvalHome(request.room)
            VStack(alignment: .leading, spacing: 0) {
                row(request.id, .yellow, name: chatName(home), line: L("허가 기한 지남 · ", "Approval timed out · ") + request.title, time: nil,
                    help: L("답이 없어서 거절로 처리했어요. 다시 요청하면 AI가 이어서 해요.", "Unanswered, so it counted as denied. Ask again and the AI goes on."),
                    dismiss: { center.dismiss(request.id) }) { discussion.open(home) }
                actions(request.id) {
                    Button(L("닫기", "Dismiss")) { center.dismiss(request.id) }
                    Button(L("다시 요청", "Ask again")) { act(request.id) { discussion.askAgain(request, open: false) } }
                        .buttonStyle(.borderedProminent).disabled(discussion.runningRooms.contains(request.room))
                }
            }
        case .split(let split):
            let id = Inbox.splitID(split)
            VStack(alignment: .leading, spacing: 0) {
                row(id, .yellow, name: discussion.conversation(split.room).title,
                    line: split.parts.contains { $0.state == .failed && !$0.removed }
                        ? L("하위 작업이 보고 없이 끝남", "A sub-room ended without a report")
                        : L("하위 작업 멈춤 · 작업 폴더는 남아 있어요", "Sub-rooms stopped · work trees kept"),
                    time: nil, help: L("이어하기 또는 버리기를 골라 주세요.", "Continue or discard them.")) { discussion.open(split.room) }
                actions(id) {
                    Button(L("버리기", "Discard")) { if Self.confirmDiscard() { discussion.splits.discardSplitLater(split.room, split.id) } }
                    Button(L("이어하기", "Continue")) { discussion.splits.resumeSplit(split.room, split.id) }.buttonStyle(.borderedProminent)
                        .disabled(!discussion.splits.canResume(split))
                }
            }
        case .copy(let copy):
            VStack(alignment: .leading, spacing: 0) {
                row(copy.id, .yellow, name: copy.name, line: copy.busy.map { L("합치는 중… · ", "Merging… · ") + $0 } ?? L("사용자 결정 필요 · ", "Needs your decision · ") + (Inbox.line(copy.why) ?? ""),
                    time: nil, help: copy.why) { discussion.open(copy.room) }
                // A late failure is red here, not only the reason line written over; while the app works the buttons are locked.
                if let error = copy.error, copy.busy == nil {
                    Text(error).font(.system(size: 11)).foregroundColor(.red).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 23).padding(.trailing, 8).padding(.bottom, 4)
                }
                actions(copy.id) {
                    if copy.busy != nil {
                        ProgressView().controlSize(.small)
                        Button(L("합치는 중…", "Merging…")) {}.buttonStyle(.borderedProminent).disabled(true)
                    } else {
                        Button(L("알림함에서 빼기", "Remove from inbox")) { discussion.openRooms.merges.dismiss(copy) }
                        Menu {
                            Button(L("test 없이 합치기…", "Merge without test…")) {
                                if Self.confirmUntested(copy.name) { act(copy.id) { discussion.openRooms.merges.mergeUntested(copy) } }
                            }
                        } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize()
                        Button(L("다시 시도 (test 후 합치기)", "Retry (test & merge)")) { act(copy.id) { discussion.openRooms.merges.retry(card: copy) } }.buttonStyle(.borderedProminent)
                    }
                }
            }
        case .failed(let room, let name, let text, _):
            VStack(alignment: .leading, spacing: 0) {
                row(room, .yellow, name: name, line: L("답변 실패 · ", "Failed · ") + text, time: nil, help: text,
                    dismiss: { discussion.markSeen(room) }) { discussion.open(room) }
                actions(room) {
                    Button(L("다시 시도", "Try again")) { act(room) { discussion.retryAnswer(room) } }
                        .buttonStyle(.borderedProminent).disabled(discussion.runningRooms.contains(room))
                }
            }
        case .job(let room, let turn, let name, let text, _):
            row(turn, .yellow, name: name, line: text, time: nil, help: text, dismiss: { discussion.dismissJobFailures(room) }) { discussion.open(room) }
                .contextMenu {
                    Button(L("채팅 열기", "Open chat")) { discussion.open(room) }
                    Button(L("알림함에서 빼기", "Remove from inbox")) { discussion.dismissJobFailures(room) }
                }
        case .login(let login) where login.account != nil:
            let id = login.account ?? ""
            VStack(alignment: .leading, spacing: 0) {
                row(login.id, .yellow, name: login.server, line: L("AI 계정 · 로그인 만료, 다시 로그인 필요", "AI account · sign-in expired, sign in again"),
                    time: nil, help: login.server, dismiss: { InboxOutside.shared.dismissAccount?(id) }, open: nil)
                if let signIn = InboxOutside.shared.signInAccount {
                    actions(login.id) { Button(L("로그인", "Sign In")) { signIn(id) }.buttonStyle(.borderedProminent) }
                }
            }
        case .login(let login) where login.note != nil:
            row(login.id, .yellow, name: login.server, line: L("외부 도구 · ", "Outside tool · ") + (login.note ?? ""), time: nil, help: login.note ?? "",
                dismiss: { InboxOutside.shared.dismissNote?(login.server) }, open: nil)
        case .login(let login):
            VStack(alignment: .leading, spacing: 0) {
                row(login.id, .yellow, name: login.server, line: login.oauth ? L("외부 도구 · 다시 로그인 필요", "Outside tool · sign in again")
                                                                         : L("외부 도구 · API 키 필요 (설정 → 외부 도구 → 편집)", "Outside tool · needs an API key (Settings → Outside tools → Edit)"),
                    time: nil, help: login.server, open: nil)
                if login.oauth, let signIn = InboxOutside.shared.signIn {
                    actions(login.id) { Button(L("로그인", "Sign In")) { signIn(login.server) }.buttonStyle(.borderedProminent) }
                }
            }
        }
    }

    // An item's buttons under its row, and why the last one did nothing.
    private func actions<Buttons: View>(_ id: UUID, @ViewBuilder _ buttons: () -> Buttons) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            if let note = details.failed[id] {
                Text(note).font(.system(size: 11)).foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) { Spacer(); buttons() }.font(.system(size: 12)).controlSize(.small)
        }
        .padding(.leading, 23).padding(.trailing, 8).padding(.bottom, 8)
    }
    private func act(_ id: UUID, _ run: () -> String?) { details.failed[id] = run() }

    static func confirmUntested(_ name: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = L("test 없이 main에 합칠까요?", "Merge into main without the test?")
        alert.informativeText = name + "\n" + L("테스트를 통과하지 못한 코드가 그대로 main에 들어갈 수 있어요. 되돌리기는 합친 뒤 카드에서 할 수 있어요.",
                                               "Code that did not pass the test can go into main as it is. You can undo it after the merge.")
        alert.addButton(withTitle: L("test 없이 합치기", "Merge without test")); alert.addButton(withTitle: L("취소", "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
    static func confirmDiscard() -> Bool {
        let alert = NSAlert()
        alert.messageText = L("하위 작업을 버릴까요?", "Discard the sub-rooms' work?")
        alert.informativeText = L("작업 폴더와 브랜치를 지워요. 합치지 않은 커밋도 같이 지워져요.", "Their work trees and branches are removed, with commits not merged.")
        alert.addButton(withTitle: L("버리기", "Discard")); alert.addButton(withTitle: L("취소", "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    // A [해석] sentence as the paper reads it, where it is, then Reject (the AI rewrites it) / Approve.
    private func interpretationBox(_ item: PaperProject.Interpretation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(PaperInbox.detail(item)).font(.system(size: 11)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            if let note = details.failed[item.id] {
                Text(note).font(.system(size: 11)).foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Text(item.file + ":\(item.line)").font(.system(size: 10, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
                Spacer()
                Button(L("거절 (고쳐 쓰기)", "Reject (rewrite)")) { decideInterpretation(item, approve: false) }
                    .help(L("[해석✗]로 표시해요. paper_check가 오류로 잡아서 AI가 다음 답에서 고쳐 쓰거나 지워요.", "Marks it [해석✗]: paper_check reports it, and the AI rewrites or removes it in its next answer."))
                Button(L("승인", "Approve")) { decideInterpretation(item, approve: true) }.buttonStyle(.borderedProminent)
                    .help(L("[해석✓]로 표시해요 (Word로 만들 때 표시는 지워져요).", "Marks it [해석✓] (the mark is dropped when the Word file is made)."))
            }
            .font(.system(size: 12)).controlSize(.small)
        }
        .padding(.leading, 23).padding(.trailing, 8).padding(.bottom, 8)
    }
    private func decideInterpretation(_ item: PaperProject.Interpretation, approve: Bool) {
        details.notice = nil
        let why = paperInbox.decide(item.id, approve: approve, discussion: discussion) ?? L("이미 처리됐어요.", "Already handled.")
        details.failed[item.id] = why.isEmpty ? nil : why
    }

    // The review's change as a diff (only the changed lines until Details), then Reject / Apply.
    private func knowledgeBox(_ change: KnowledgeApproval) -> some View {
        diffBox(change.id, change.diff) { decide(change, apply: $0) }
    }
    private func diffBox(_ id: UUID, _ all: [KnowledgeDiffLine], decide: @escaping (Bool) -> Void) -> some View {
        let open = details.open.contains(id)
        let lines = open ? all : Array(KnowledgeApproval.short(all).prefix(8))
        return VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.marked).font(.system(size: 10, design: .monospaced))
                        .foregroundColor(line.kind == .same ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(line.kind == .removed ? Color.red.opacity(0.14) : line.kind == .added ? Color.green.opacity(0.16) : .clear)
                }
            }
            .textSelection(.enabled).padding(6).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            if let note = details.failed[id] {
                Text(note).font(.system(size: 11)).foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if lines.count < all.count || open {
                    Button(open ? L("접기", "Less") : L("자세히", "Details")) {
                        if open { details.open.remove(id) } else { details.open.insert(id) }
                    }
                    .buttonStyle(.plainHit).foregroundColor(.accentColor).frame(minHeight: 22)
                }
                Spacer()
                Button(L("거절", "Reject")) { decide(false) }
                Button(L("적용", "Apply")) { decide(true) }.buttonStyle(.borderedProminent)
            }
            .font(.system(size: 12)).controlSize(.small)
        }
        .padding(.leading, 23).padding(.trailing, 8).padding(.bottom, 8)
    }

    private func dismiss(_ room: UUID, name: String) {
        details.notice = nil
        if discussion.dismissInputRequest(room) { details.undo = (room, name.isEmpty ? L("새 대화", "New chat") : name) }
    }

    private func restore(_ room: UUID) {
        details.undo = nil
        if !discussion.restoreInputRequest(room) {
            details.notice = L("그 사이 답장했거나 대화가 바뀌어서 되돌리지 않았어요.", "Not brought back: the chat was answered or changed since.")
        }
    }

    private func decide(_ change: KnowledgeApproval, apply: Bool) {
        details.notice = nil
        notice(change.title, KnowledgeApproval.decide(change.id, apply: apply), id: change.id)
    }
    private func notice(_ title: String, _ decision: KnowledgeApproval.Decision, id: UUID) {
        switch decision {
        case .applied, .rejected: details.failed[id] = nil
        case .changed:
            details.failed[id] = nil
            details.notice = L("\(title): 회의 뒤에 바뀌어서 적용하지 않고 닫았어요.", "\(title) changed after the review, so it was closed without applying.")
        case .failed(let why): details.failed[id] = why
        }
    }

    // The approval's chat as the sidebar names it outside its folder ("코디네이터 · <project>" for a coordinator).
    private func chatName(_ room: UUID) -> String {
        guard let chat = discussion.conversations.first(where: { $0.id == room }), chat.coordinatorOf != nil else { return discussion.approvalChatName(room) }
        return SidebarChatName.of(chat, inFolder: false, todo: todos.snapshot, names: projectInfo.names)
    }

    // Name (chat or project) over one line of what it is, the time left on the right; the whole row opens it. A row that
    // can leave without an answer (`dismiss`) shows ✓ in the time's place while the pointer is over it.
    private func row(_ id: UUID, _ color: Color, name: String, line: String, time: String?, help: String,
                     dismiss: (() -> Void)? = nil, open: (() -> Void)?) -> some View {
        let key = "inbox." + id.uuidString
        return HStack(alignment: .top, spacing: 8) {
            Circle().fill(color).frame(width: 7, height: 7).padding(.top, 5)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(name.isEmpty ? L("새 대화", "New chat") : name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 4)
                    if let dismiss, discussion.hoverKey == key {
                        Button(action: dismiss) { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).frame(width: 20, height: 18) }
                            .buttonStyle(.plainHit).foregroundColor(.secondary)
                            .help(L("알림함에서 빼기 (답은 채팅에 남아요)", "Remove from inbox (the answer stays in the chat)"))
                    } else if let time {
                        Text(time).font(.system(size: 10).monospacedDigit()).foregroundColor(.secondary).lineLimit(1).fixedSize()
                    }
                }
                Text(line).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(2).truncationMode(.tail)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(open != nil && discussion.hoverKey == key ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture { open?() }
        .onHover { inside in discussion.hover(key, inside) }
        .help(help)
        .accessibilityAddTraits(open == nil ? [] : .isButton)
    }
}

