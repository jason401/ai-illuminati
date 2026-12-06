import SwiftUI
import AppKit
import AILocalization
import AIProjects
import AIChat

// Project info's "Project memory" section: the notes every AI of the project shares (AIProjects ProjectMemory.swift).
// The AIs add and replace notes without asking, so this is where the user checks them: edit, pin, archive, delete
// for good, and undo any change (or a whole meeting cleanup) from the history. All saving goes through the store.

// The section's typing and choices (an ObservableObject: this Mac's Command Line Tools cannot build SwiftUI's @State).
final class ProjectMemoryDraft: ObservableObject {
    static let shared = ProjectMemoryDraft()
    @Published var query = ""
    @Published var archive = false      // the archive instead of the active notes
    @Published var history = false
    @Published var editing: UUID?
    @Published var text = ""
    @Published var kind = ProjectMemoryNote.Kind.decision
    @Published var verified = false
    @Published var message: String?
    // Project info shows the section folded to its title line until it is opened; the choice is kept (the window is always open).
    @Published var open = UserDefaults.app.bool(forKey: "projectInfo.memoryOpen") { didSet { UserDefaults.app.set(open, forKey: "projectInfo.memoryOpen") } }
}

// The screen's "근거 확인 필요" marks (AIProjects ProjectMemoryEvidence), checked off the main thread when the notes
// change, a window shows them (opened or shown again), and when HEAD may have moved: a project turn ended (its work
// released) or the app came back to the front (a commit or rebase in a terminal). The check keeps its own cache by
// note and HEAD, so Git runs rarely.
final class ProjectMemoryEvidenceMarks: ObservableObject {
    static let shared = ProjectMemoryEvidenceMarks()
    @Published private(set) var missing: [String: [UUID: ProjectMemoryEvidence.Missing]] = [:]
    private var checked: [String: Int] = [:]   // project → the store revision last checked
    private let queue = DispatchQueue(label: "ai-illuminati.memory-evidence", qos: .utility)
    private var watchers: [NSObjectProtocol] = []

    private init() {
        watchers = [Notification.Name.projectReleased, NSApplication.didBecomeActiveNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in self?.recheckAll() }
        }
    }

    // Cheap when nothing changed: `roots` is read only when a check starts.
    func refresh(_ project: String, revision: Int, roots: () -> [String]) {
        guard checked[project] != revision else { return }
        checked[project] = revision
        let notes = ProjectMemoryStore.shared.notes(project), dirs = roots()
        queue.async {
            let found = ProjectMemoryEvidence.check(notes, roots: dirs)
            DispatchQueue.main.async { if self.missing[project] != found { self.missing[project] = found } }
        }
    }
    // The next draw checks again; the shown sections draw now.
    func stale(_ project: String) { checked[project] = nil; objectWillChange.send() }
    private func recheckAll() {
        guard !checked.isEmpty else { return }
        checked = [:]; objectWillChange.send()
    }
}

struct ProjectMemorySection: View {
    @ObservedObject var discussion: Discussion
    let project: String   // SidebarProjects.key
    var full = false      // every note (its own window); Project info shows a short list per kind
    @ObservedObject var draft = ProjectMemoryDraft.shared   // the window has its own, so editing there leaves the tab alone
    @ObservedObject private var memory = ProjectMemoryStore.shared
    @ObservedObject private var todos = TodoStore.shared
    @ObservedObject private var marks = ProjectMemoryEvidenceMarks.shared

    static let shownChanges = 100
    static let shortList = 3   // notes per kind on Project info; the rest in the window
    private static let cleanupsBeforeSuggestion = 3

    var body: some View {
        let _ = memory.revision
        let notes = memory.notes(project)
        let active = notes.filter { $0.state == .active }, archived = notes.filter { $0.state == .archived }
        let history = memory.history(project)
        let uses = memory.usage(project)   // not published: read on each redraw, and again when the window is shown
        let folded = !full && !draft.open
        let _ = folded ? () : marks.refresh(project, revision: memory.revision, roots: roots)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if full {
                    Label(L("프로젝트 기억", "Project memory"), systemImage: "brain.head.profile").font(.system(size: 15, weight: .semibold))
                } else {
                    // The title line folds and unfolds the notes; folded, it still says how many there are.
                    Button(action: { draft.open.toggle() }) {
                        HStack(spacing: 6) {
                            Label(L("프로젝트 기억", "Project memory"), systemImage: "brain.head.profile").font(.system(size: 15, weight: .semibold))
                            Image(systemName: folded ? "chevron.right" : "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
                            if folded && !notes.isEmpty {
                                Text(L("사용 중 \(active.count) · 보관 \(archived.count)", "In use \(active.count) · Archive \(archived.count)"))
                                    .font(.system(size: 12)).foregroundColor(.secondary)
                            }
                        }
                        .frame(minHeight: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plainHit).foregroundColor(.primary)
                    .help(folded ? L("메모 펼치기", "Show the notes") : L("메모 접기", "Hide the notes"))
                }
                Spacer(minLength: 6)
                if !full && !notes.isEmpty {
                    Button(L("새 창에서 보기", "Open in window")) { ProjectMemoryWindow.shared.show(discussion: discussion, project: project) }
                        .controlSize(.small)
                }
                Button(L("지금 정리", "Clean up now")) { cleanNow() }
                    .controlSize(.small)
                    .disabled(discussion.anyRunning || discussion.importingMaterials || !discussion.stoppingRooms.isEmpty
                              || todos.snapshot.items.contains { $0.state == .running })
            }
            if folded {
                if let message = draft.message { Text(message).font(.system(size: 12)).foregroundColor(.red) }
            } else {
                Text(L("이 프로젝트의 AI들이 함께 읽고 쓰는 메모예요. AI가 묻지 않고 추가·대체하니, 여기서 확인하고 고치거나 되돌리세요.",
                       "Notes every AI of this project reads and writes. The AIs add and replace them without asking: check them here, fix or undo."))
                    .font(.system(size: 12)).foregroundColor(.secondary)
                cleanupSummary(active: active, history: history)
                HStack(spacing: 8) {
                    TextField(L("메모 검색", "Search notes"), text: $draft.query).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                    Picker("", selection: $draft.archive) {
                        Text(L("사용 중 \(active.count)", "In use \(active.count)")).tag(false)
                        Text(L("보관함 \(archived.count)", "Archive \(archived.count)")).tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 220)
                    Spacer(minLength: 6)
                    Button(draft.history ? L("변경 기록 닫기", "Hide history") : L("변경 기록 \(history.count)", "History \(history.count)")) {
                        draft.history.toggle()
                    }
                    .controlSize(.small).disabled(history.isEmpty)
                }
                if let message = draft.message { Text(message).font(.system(size: 12)).foregroundColor(.red) }
                if draft.history { changes(history, notes: notes) }
                let shown = Self.filter(draft.archive ? archived : active, draft.query)
                if shown.isEmpty {
                    Text(notes.isEmpty ? L("아직 메모가 없어요. 이 프로젝트의 대화에서 AI가 남기면 여기 보여요.", "No notes yet. When an AI saves one in a chat of this project, it shows here.")
                         : draft.query.isEmpty ? (draft.archive ? L("보관된 메모가 없어요.", "No archived notes.") : L("사용 중인 메모가 없어요.", "No notes in use."))
                         : L("찾는 메모가 없어요.", "No note matches."))
                        .font(.system(size: 12)).foregroundColor(.secondary)
                }
                ForEach(ProjectMemoryNote.Kind.allCases, id: \.self) { kind in
                    let list = shown.filter { $0.kind == kind }
                    // A search shows every match; otherwise the tab keeps the pinned and newest few.
                    let short = full || !draft.query.isEmpty ? list : Array(list.prefix(Self.shortList))
                    if !list.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(Self.title(kind) + " \(list.count)").font(.system(size: 12, weight: .semibold)).foregroundColor(.secondary)
                            ForEach(short) { row($0, all: notes, uses: uses) }
                            if short.count < list.count {
                                Button(L("\(list.count - short.count)개 더 보기 (새 창)", "\(list.count - short.count) more (in a window)")) {
                                    ProjectMemoryWindow.shared.show(discussion: discussion, project: project)
                                }
                                .buttonStyle(.link).font(.system(size: 12)).padding(.leading, 24)
                            }
                        }
                    }
                }
            }
        }
        .onChange(of: project) { _ in draft.editing = nil; draft.message = nil; marks.stale(project) }
        .onAppear { marks.stale(project) }   // the info tab or window opened: HEAD or files may have moved since
    }

    // Pinned first, then the newest; words match the text or the AI's name.
    static func filter(_ notes: [ProjectMemoryNote], _ query: String) -> [ProjectMemoryNote] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        return notes.filter { n in words.allSatisfy { n.text.lowercased().contains($0) || (n.by ?? "").lowercased().contains($0) } }
            .sorted { $0.pinned != $1.pinned ? $0.pinned : $0.createdAt > $1.createdAt }
    }

    static func title(_ kind: ProjectMemoryNote.Kind) -> String {
        switch kind {
        case .decision: return L("결정·사실", "Decisions and facts")
        case .progress: return L("진행 상황", "Progress")
        case .log: return L("작업 기록", "Work log")
        }
    }

    static func day(_ date: Date) -> String {
        let f = DateFormatter(); f.locale = AppLanguage.current.locale; f.dateStyle = .medium; f.timeStyle = .short
        return f.string(from: date)
    }

    private func cleanNow() {
        draft.message = ChatLinksApp.cleanProjectMemory(in: discussion, project: project) ? nil
            : L("정리를 시작할 수 없어요. 앱이 쉬고 있고 이 프로젝트에 참여할 수 있는 AI가 두 명 이상이어야 해요.",
                "Cleanup could not start. The app must be idle and at least two AIs must be able to join this project.")
    }

    @ViewBuilder private func cleanupSummary(active: [ProjectMemoryNote], history: [ProjectMemoryChange]) -> some View {
        let records = ProjectMemoryCleanup.records(project)
        let undone = ProjectMemoryStore.undone(history)
        let batches = Dictionary(grouping: history.indices.compactMap { index in
            history[index].batch.map { (id: $0, index: index) }
        }, by: \.id).mapValues { $0.map(\.index) }
        if let last = records.last {
            let batch = batches[last.id, default: []]
            let reverted = batch.filter(undone.contains).count
            let counts = L("합침 \(last.merged) · 고침 \(last.fixed) · 보관 \(last.archived)",
                           "Merged \(last.merged) · Fixed \(last.fixed) · Archived \(last.archived)")
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text([L("마지막 정리: ", "Last cleanup: ") + Self.day(last.at), last.attendees.joined(separator: ", ")]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                    Text(counts)
                    if reverted > 0 {
                        Text(reverted == batch.count ? L("되돌림", "Undone") : L("일부 되돌림", "Partially undone"))
                    }
                }
                Spacer(minLength: 6)
                if !batch.isEmpty && reverted == 0 {
                    Button(L("되돌리기", "Undo")) { report(memory.undo(batch: last.id, project: project)) }
                        .controlSize(.small)
                }
            }
            .font(.system(size: 12)).foregroundColor(.secondary)
        }
        let completed = records.filter { record in
            batches[record.id, default: []].allSatisfy { !undone.contains($0) }
        }
        if completed.count >= Self.cleanupsBeforeSuggestion {
            let cutoff = completed[completed.count - Self.cleanupsBeforeSuggestion].at
            let interrupted = Set(history.lazy.filter { $0.at >= cutoff }.flatMap(\.notes)
                .filter { $0.state != .active || $0.kind != .decision || !$0.verified }.map(\.id))
            let decisions = Self.filter(active.filter {
                $0.kind == .decision && $0.verified && $0.createdAt < cutoff && !interrupted.contains($0.id)
            }, "")
            if !decisions.isEmpty {
                DisclosureGroup(L("AGENTS.md 규칙으로 올릴까요?", "Promote to AGENTS.md rules?")) {
                    ForEach(decisions) { note in
                        Text(note.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 2)
                    }
                }
                .font(.system(size: 12))
            }
        }
    }

    // MARK: A note

    private func row(_ note: ProjectMemoryNote, all: [ProjectMemoryNote], uses: [String: UsageEntry]) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: note.pinned ? "pin.fill" : "circle.fill")
                .font(.system(size: note.pinned ? 11 : 5)).foregroundColor(note.pinned ? .orange : .secondary)
                .frame(width: 18, height: 18)
            if draft.editing == note.id { editor(note) } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(note.text).font(.system(size: 13)).textSelection(.enabled).lineLimit(full ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true).help(full ? "" : note.text)
                    Text(meta(note, all: all, use: uses[note.id.uuidString])).font(.system(size: 11)).foregroundColor(.secondary)
                    if note.state == .active, let gone = marks.missing[project]?[note.id] {
                        Label(L("근거 확인 필요", "Check the evidence"), systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11)).foregroundColor(.orange).help(Self.evidence(gone))
                    }
                }
                Spacer(minLength: 6)
                buttons(note)
            }
        }
        .padding(.vertical, 2)
    }

    // The project's Git work trees, for the evidence check.
    private func roots() -> [String] {
        SidebarProjects.group(discussion.listedConversations.filter(\.hasContent), todo: todos.snapshot, pinned: [])
            .projects.first { $0.id == project }?.bindings.filter { !$0.isDocuments }.map(\.root) ?? []
    }

    static func evidence(_ gone: ProjectMemoryEvidence.Missing) -> String {
        L("이 메모가 가리키는 근거가 지금 저장소에 없어요 (rebase·force push, 이름 바꿈 등). 메모는 그대로 두고 표시만 해요. 정리 회의가 새 근거를 찾으면 고쳐요.",
          "The evidence this note cites is not in the repository now (a rebase, force push or rename). The note is kept as it is; the cleanup meeting fixes it when it finds new evidence.")
            + (gone.commits.isEmpty ? "" : "\ncommit: " + gone.commits.joined(separator: ", "))
            + (gone.paths.isEmpty ? "" : L("\n경로: ", "\npath: ") + gone.paths.joined(separator: ", "))
    }

    private func meta(_ note: ProjectMemoryNote, all: [ProjectMemoryNote], use: UsageEntry?) -> String {
        var parts = [note.by ?? "AI", Self.day(note.createdAt), note.verified ? L("확인됨", "Checked") : L("추측", "Guess"), UsageEntry.line(use)]
        if note.pinned { parts.append(L("고정", "Pinned")) }
        if note.replaces != nil { parts.append(L("이전 메모 대체", "Replaced an earlier note")) }
        if note.state == .archived {
            let by = note.replacedBy.flatMap { id in all.first { $0.id == id } }
            parts.append(by.map { L("새 메모로 대체됨: ", "Replaced by: ") + String($0.text.prefix(40)) } ?? L("보관됨", "Archived"))
        }
        return parts.joined(separator: " · ")
    }

    private func buttons(_ note: ProjectMemoryNote) -> some View {
        HStack(spacing: 2) {
            if let chat = note.chat {
                icon("arrow.up.forward.square", L("이 메모를 쓴 대화로 가기", "Go to the chat it was written in")) {
                    if !discussion.openTurn(chat, turn: note.message) { draft.message = L("그 대화는 이제 없어요.", "That chat is gone.") }
                }
            }
            icon("pencil", L("고치기", "Edit")) {
                draft.editing = note.id; draft.text = note.text; draft.kind = note.kind; draft.verified = note.verified; draft.message = nil
            }
            icon(note.pinned ? "pin.slash" : "pin", note.pinned ? L("고정 해제", "Unpin") : L("고정 (AI에게 늘 먼저 보여 줌)", "Pin (always shown to the AIs first)")) {
                report(memory.setPinned(note.id, !note.pinned, project: project))
            }
            if note.state == .archived {
                icon("tray.and.arrow.up", L("보관함에서 꺼내기", "Restore from the archive")) { report(memory.restore(note.id, project: project)) }
            } else {
                icon("archivebox", L("보관 (AI에게 안 보이고 검색에는 남음)", "Archive (hidden from the AIs, still searchable)")) {
                    report(memory.archive(note.id, project: project))
                }
            }
            icon("trash", L("완전 삭제…", "Delete for good…"), tint: .red) { confirmDelete(note) }
        }
    }

    private func icon(_ name: String, _ help: String, tint: Color = .secondary, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).font(.system(size: 12)).frame(width: 22, height: 22) }
            .buttonStyle(.plainHit).foregroundColor(tint).help(help)
    }

    private func editor(_ note: ProjectMemoryNote) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(L("메모 (한 줄)", "Note (one line)"), text: $draft.text).textFieldStyle(.roundedBorder)
            HStack(spacing: 8) {
                Picker("", selection: $draft.kind) {
                    ForEach(ProjectMemoryNote.Kind.allCases, id: \.self) { Text(Self.title($0)).tag($0) }
                }
                .labelsHidden().frame(maxWidth: 160)
                Toggle(L("확인됨", "Checked"), isOn: $draft.verified).toggleStyle(.checkbox)
                Spacer(minLength: 6)
                Button(L("취소", "Cancel")) { draft.editing = nil }.controlSize(.small)
                Button(L("저장", "Save")) {
                    if report(memory.edit(note.id, text: draft.text, kind: draft.kind, verified: draft.verified, project: project)) { draft.editing = nil }
                }
                .controlSize(.small).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func confirmDelete(_ note: ProjectMemoryNote) {
        let alert = NSAlert()
        alert.messageText = L("이 메모를 완전히 삭제할까요?", "Delete this note for good?")
        alert.informativeText = L("메모와 변경 기록에서 이 내용이 지워지고 되돌릴 수 없어요. 같은 내용의 다른 메모도 함께 지워지고, AI나 정리 회의가 같은 내용을 다시 넣지 못해요.\n\n",
                                  "Its text is removed from the notes and the history and cannot be undone. Notes with the same text go too, and no AI or meeting cleanup can add it again.\n\n")
            + note.text
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("완전 삭제", "Delete"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        report(memory.delete(note.id, project: project))
    }

    // Shows why a change was refused; true when it was saved.
    @discardableResult private func report(_ outcome: ProjectMemoryStore.Outcome) -> Bool {
        if case .refused(let why) = outcome { draft.message = Self.refusal(why); return false }
        draft.message = nil
        return true
    }

    // The store explains refusals in English for the AIs; the user gets them in their language.
    static func refusal(_ why: String) -> String {
        let known: [(String, String, String)] = [
            ("could not be cleaned", "기록에서는 지웠지만 사본 파일(memory.json)을 정리하지 못했어요. 다음에 메모가 바뀔 때 다시 써져요.",
             "Deleted from the history, but the copy (memory.json) could not be cleaned; it is written again with the next change."),
            ("later change", "뒤에 같은 메모를 바꾼 변경이 있어요. 그 변경부터 되돌리세요.", "A later change touched the same note: undo that one first."),
            ("already undone", "이미 되돌린 변경이에요.", "That change was already undone."),
            ("cannot be undone", "완전 삭제는 되돌릴 수 없어요.", "A delete for good cannot be undone."),
            ("deleted this note", "완전 삭제한 내용이 다시 생기게 돼서 되돌리지 않았어요.", "That would bring back a deleted text, so nothing was undone."),
            ("Nothing to undo", "되돌릴 것이 없어요. 메모가 이미 그때와 같아요.", "Nothing to undo: the notes are already as they were."),
            ("Too long", "메모가 너무 길어요 (\(ProjectMemoryStore.textLimit)자까지).", "Too long (at most \(ProjectMemoryStore.textLimit) characters)."),
            ("one line", "메모를 한 줄로 써 주세요.", "Write the note in one line."),
            ("could not be read", "이 Mac의 프로젝트 기억 파일을 읽을 수 없어 아무것도 저장하지 않았어요.", "Project memory on this Mac could not be read, so nothing was saved."),
            ("could not be saved", "프로젝트 기억을 저장하지 못했어요.", "Project memory could not be saved."),
        ]
        if let hit = known.first(where: { why.contains($0.0) }) { return L(hit.1, hit.2) }
        return L("바꾸지 못했어요: ", "Not changed: ") + why
    }

    // MARK: History

    // The newest changes first: who, when, what, with an undo for each change and for a whole meeting cleanup.
    private func changes(_ history: [ProjectMemoryChange], notes: [ProjectMemoryNote]) -> some View {
        let undone = ProjectMemoryStore.undone(history)
        let newest = Array(history.indices.reversed().prefix(Self.shownChanges))
        let firstOfBatch = Dictionary(newest.compactMap { i in history[i].batch.map { ($0, i) } }, uniquingKeysWith: { a, _ in a })
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(newest, id: \.self) { i in
                let change = history[i]
                if let batch = change.batch, firstOfBatch[batch] == i {
                    HStack(spacing: 6) {
                        Text(L("정리 회의 ", "Meeting cleanup ") + Self.day(change.at)).font(.system(size: 12, weight: .semibold))
                        Spacer(minLength: 6)
                        Button(L("이 정리 전체 되돌리기", "Undo this whole cleanup")) { report(memory.undo(batch: batch, project: project)) }
                            .controlSize(.small)
                    }
                    .padding(.top, 4)
                }
                HStack(alignment: .top, spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Self.summary(change, notes: notes)).font(.system(size: 12)).lineLimit(2)
                            .strikethrough(undone.contains(i)).foregroundColor(undone.contains(i) ? .secondary : .primary)
                        Text(["#\(i + 1)", Self.who(change), Self.day(change.at)].joined(separator: " · ") + (undone.contains(i) ? L(" · 되돌림", " · Undone") : ""))
                            .font(.system(size: 11)).foregroundColor(.secondary)
                    }
                    .padding(.leading, change.batch == nil ? 0 : 12)
                    Spacer(minLength: 6)
                    if change.action != "delete" && !undone.contains(i) {
                        Button(L("되돌리기", "Undo")) { report(memory.undo([i], project: project)) }.controlSize(.small)
                    }
                }
            }
            if history.count > Self.shownChanges {
                Text(L("최근 \(Self.shownChanges)개만 보여요 (전체 \(history.count)개).", "Showing the newest \(Self.shownChanges) of \(history.count) changes."))
                    .font(.system(size: 11)).foregroundColor(.secondary)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    static func who(_ change: ProjectMemoryChange) -> String {
        switch change.who {
        case ProjectMemoryChange.byUser: return L("나", "You")
        case ProjectMemoryChange.byMeeting: return L("회의", "Meeting")
        case let name?: return name
        case nil: return "AI"
        }
    }

    static func summary(_ change: ProjectMemoryChange, notes: [ProjectMemoryNote]) -> String {
        func text(_ n: ProjectMemoryNote) -> String { n.state == .deleted ? L("(완전 삭제된 내용)", "(deleted text)") : "\"" + n.text + "\"" }
        switch change.action {
        case "add": return L("추가: ", "Added: ") + text(change.note)
        case "replace": return L("대체: ", "Replaced: ") + (change.archived.map(text) ?? "") + " → " + text(change.note)
        case "edit": return L("고침: ", "Edited: ") + text(change.note)
        case "pin": return L("고정: ", "Pinned: ") + text(change.note)
        case "unpin": return L("고정 해제: ", "Unpinned: ") + text(change.note)
        case "archive": return L("보관: ", "Archived: ") + text(change.note)
        case "restore": return L("보관함에서 꺼냄: ", "Restored: ") + text(change.note)
        case "delete":
            let count = 1 + (change.others?.count ?? 0)
            return count > 1 ? L("완전 삭제 (메모 \(count)개)", "Deleted for good (\(count) notes)") : L("완전 삭제", "Deleted for good")
        case "undo":
            let lines = (change.undoes ?? []).map { "#\($0 + 1)" }.joined(separator: ", ")
            return L("되돌림 (\(lines)): ", "Undid (\(lines)): ") + change.notes.map(text).joined(separator: ", ")
        default: return change.action + ": " + text(change.note)
        }
    }
}

// MARK: - The window

// Every note of one project in a window of its own, so Project info can stay short as the notes grow.
final class ProjectMemoryWindow {
    static let shared = ProjectMemoryWindow()
    private var windows: [String: NSWindow] = [:]   // by project key

    func show(discussion: Discussion, project: String) {
        if windows[project] == nil {
            let view = ScrollView {
                ProjectMemorySection(discussion: discussion, project: project, full: true, draft: ProjectMemoryDraft())
                    .padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            let host = NSHostingController(rootView: view)
            host.sizingOptions = []
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            let name = ProjectInfoStore.shared.names[project] ?? (project as NSString).lastPathComponent
            w.title = L("프로젝트 기억 — ", "Project memory — ") + name
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 520, height: 400)
            w.setContentSize(NSSize(width: 820, height: 720))
            w.center()
            w.setFrameAutosaveName("AIIlluminatiProjectMemoryWindow")
            windows[project] = w
        } else {
            ProjectMemoryStore.shared.objectWillChange.send()   // uses since it was last open (UsageLog publishes nothing)
        }
        // Files or HEAD may have changed since the info tab checked: the window, new or shown again, checks again.
        ProjectMemoryEvidenceMarks.shared.stale(project)
        NSApp.activate(ignoringOtherApps: true)
        windows[project]?.makeKeyAndOrderFront(nil)
    }
}
