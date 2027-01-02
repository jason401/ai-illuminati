import SwiftUI
import AILocalization

// The chat's sticky notes, a tab of the right panel (ChatNotes): the list, and one note open with who wrote which line
// and its history, each change with Undo. The AIs write through their note tools; every answer reads the pinned and newest.
struct NotesPanel: View {
    let room: UUID
    @ObservedObject var notes = ChatNotes.shared

    var body: some View {
        Group {
            if let id = notes.opened, let note = notes.book?.note(id) { NoteEditor(note: note, notes: notes) }
            else { NoteList(notes: notes) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { notes.open(room) }
        .onChange(of: room) { notes.open($0) }
        .onDisappear { notes.flush() }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { notes.askDelete != nil }, set: { if !$0 { notes.askDelete = nil } }), titleVisibility: .visible) {
            Button(L("삭제", "Delete"), role: .destructive) { if let id = notes.askDelete { notes.delete(id) }; notes.askDelete = nil }
            Button(L("취소", "Cancel"), role: .cancel) { notes.askDelete = nil }
        }
        .confirmationDialog(L("보관함의 노트 \(notes.book?.archived.count ?? 0)개를 모두 지울까요? 되돌릴 수 없어요.", "Delete all \(notes.book?.archived.count ?? 0) archived notes? This can't be undone."),
                            isPresented: $notes.askEmpty, titleVisibility: .visible) {
            Button(L("보관함 비우기", "Empty archive"), role: .destructive) { notes.emptyArchive(); notes.askEmpty = false }
            Button(L("취소", "Cancel"), role: .cancel) { notes.askEmpty = false }
        }
    }
    private var deleteTitle: String {
        let title = notes.askDelete.flatMap { notes.book?.note($0)?.title } ?? ""
        return L("「\(title)」 노트를 지울까요? 되돌릴 수 없어요.", "Delete the note “\(title)”? This can't be undone.")
    }
}

// How a note's color looks and is called.
enum NoteLook {
    static func color(_ tint: ChatNote.Tint) -> Color {
        switch tint {
        case .yellow: return Color(red: 0.93, green: 0.76, blue: 0.18)
        case .blue: return Color(red: 0.30, green: 0.55, blue: 0.98)
        case .green: return Color(red: 0.27, green: 0.74, blue: 0.42)
        case .pink: return Color(red: 0.93, green: 0.36, blue: 0.58)
        case .gray: return Color(white: 0.55)
        }
    }
    static func name(_ tint: ChatNote.Tint) -> String {
        switch tint {
        case .yellow: return L("노랑", "Yellow")
        case .blue: return L("파랑", "Blue")
        case .green: return L("초록", "Green")
        case .pink: return L("분홍", "Pink")
        case .gray: return L("회색", "Gray")
        }
    }
}

enum NoteTime {
    // "방금", "12분 전", "10:42" today, else the day.
    static func short(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return L("방금", "just now") }
        if seconds < 3600 { return L("\(Int(seconds / 60))분 전", "\(Int(seconds / 60)) min ago") }
        let format = DateFormatter()
        format.dateFormat = Calendar.current.isDate(date, inSameDayAs: now) ? "HH:mm" : "M/d"
        return format.string(from: date)
    }
    static func clock(_ date: Date) -> String { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: date) }
}

// "AI" or "나" in a small round badge.
private struct WhoBadge: View {
    let ai: Bool
    var body: some View {
        Text(ai ? "AI" : L("나", "Me")).font(.system(size: 10, weight: .semibold))
            .foregroundColor(ai ? Color(red: 0.45, green: 0.65, blue: 1) : .orange)
            .frame(width: 24, height: 24)
            .background(Circle().fill((ai ? Color.blue : Color.orange).opacity(0.22)))
            .help(ai ? L("AI가 마지막으로 고쳤어요", "An AI changed it last") : L("내가 마지막으로 고쳤어요", "I changed it last"))
    }
}

private struct NoteList: View {
    @ObservedObject var notes: ChatNotes

    var body: some View {
        let book = notes.book ?? NoteBook()
        let list = notes.showArchive ? book.archived : book.ordered
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if notes.showArchive {
                    Button(action: { notes.showArchive = false }) { Label(L("목록", "Notes"), systemImage: "chevron.left") }.buttonStyle(.link)
                    Text(L("보관함 \(list.count)개", "Archive: \(list.count)")).font(.system(size: 12)).foregroundColor(.secondary)
                    Button(L("보관함 비우기", "Empty archive")) { notes.askEmpty = true }.buttonStyle(.link).foregroundColor(.red).disabled(list.isEmpty)
                } else {
                    Text(L("이 대화의 노트 \(book.live.count)", "Notes in this chat: \(book.live.count)")).font(.system(size: 12)).foregroundColor(.secondary)
                }
                Spacer()
                if !notes.showArchive {
                    Button(action: { notes.create() }) { Image(systemName: "plus") }
                        .buttonStyle(.borderless).disabled(book.live.count >= NoteBook.maxNotes || notes.book == nil)
                        .help(book.live.count >= NoteBook.maxNotes ? L("노트는 \(NoteBook.maxNotes)개까지예요. 하나를 보관해 주세요.", "At most \(NoteBook.maxNotes) notes. Archive one first.")
                                                                  : L("새 노트", "New note"))
                        .accessibilityLabel(L("새 노트", "New note"))
                }
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8)
            if let error = notes.error { Text(error).font(.system(size: 11)).foregroundColor(.red).padding(.horizontal, 14).padding(.bottom, 6) }
            if list.isEmpty {
                Text(notes.showArchive ? L("보관한 노트가 없어요.", "No archived notes.")
                     : L("아직 노트가 없어요. + 로 만들거나 AI에게 \"노트에 저장해줘\"라고 해 보세요. 나와 AI 모두 쓸 수 있고, 누가 고쳤는지 남아요.",
                         "No notes yet. Make one with +, or ask the AI to \"save it to a note\". You and the AIs both write here; every change shows who made it."))
                    .font(.system(size: 13)).foregroundColor(.secondary).padding(.horizontal, 14).padding(.top, 6)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(list) { note in
                            NoteCard(note: note).onTapGesture { notes.show(note.id) }
                                .contextMenu { NoteMenu(note: note, notes: notes) }
                        }
                    }
                    .padding(.horizontal, 12).padding(.bottom, 10)
                }
            }
            if !notes.showArchive {
                HStack(spacing: 4) {
                    Button(L("보관함 \(book.archived.count)개", "Archive: \(book.archived.count)")) { notes.showArchive = true }
                        .buttonStyle(.link).disabled(book.archived.isEmpty)
                    Text(L("· AI가 읽는 노트: 핀 + 최근 (최대 \(NoteBook.maxNotes)개)", "· The AI reads: pinned + newest (at most \(NoteBook.maxNotes))"))
                        .foregroundColor(.secondary).lineLimit(1)
                }
                .font(.system(size: 11)).padding(.horizontal, 14).padding(.vertical, 10)
            }
        }
    }
}

// One sticky note in the list: its color, title, the first two lines and who changed it last.
struct NoteCard: View {
    let note: ChatNote
    var body: some View {
        let done = note.status == .done
        let tint = done ? NoteLook.color(.gray) : NoteLook.color(note.tint)
        let lines = note.text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.prefix(2)
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text((done ? "✓ " : "") + note.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Spacer()
                if note.pinned { Text(L("핀", "Pinned")).font(.system(size: 11)).foregroundColor(tint) }
            }
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(.system(size: 12.5)).lineLimit(1).foregroundColor(.primary.opacity(done ? 0.6 : 0.9))
            }
            HStack {
                Text(NoteTime.short(note.updated) + " · " + (done ? L("완료", "Done")
                     : note.updatedBy.map { _ in note.history.last?.kind == .create ? L("AI가 만듦", "made by an AI") : L("AI가 수정", "changed by an AI") } ?? L("내가 수정", "changed by me")))
                    .font(.system(size: 11)).foregroundColor(.secondary)
                Spacer()
                if !done { WhoBadge(ai: note.updatedBy != nil) }
            }
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(tint.opacity(done ? 0.10 : 0.24)))
        .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 2).fill(tint).frame(width: 4).padding(.vertical, 1) }
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(tint.opacity(done ? 0.3 : 0.6), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

// The same choices in a card's right-click menu and the open note's … menu.
private struct NoteMenu: View {
    let note: ChatNote
    let notes: ChatNotes
    var body: some View {
        if note.status != .archived {
            Button(note.pinned ? L("핀 해제", "Unpin") : L("핀 고정", "Pin")) { notes.apply { $0.arrange(note.id, pinned: !note.pinned) } }
            Menu(L("색", "Color")) {
                ForEach(ChatNote.Tint.allCases, id: \.self) { tint in Button(NoteLook.name(tint)) { notes.apply { $0.arrange(note.id, tint: tint) } } }
            }
            Button(note.status == .done ? L("완료 해제", "Not done") : L("완료", "Done")) { notes.apply { try $0.setStatus(note.id, note.status == .done ? .active : .done, by: nil) } }
            if note.status == .active {
                Button(L("위로", "Move up")) { notes.apply { $0.move(note.id, by: -1) } }
                Button(L("아래로", "Move down")) { notes.apply { $0.move(note.id, by: 1) } }
            }
            Divider()
            Button(L("보관함으로", "Archive")) { notes.apply { try $0.setStatus(note.id, .archived, by: nil) }; if notes.opened == note.id { notes.show(nil) } }
        } else {
            Button(L("보관함에서 꺼내기", "Restore")) { notes.apply { try $0.setStatus(note.id, .active, by: nil) } }
        }
        Divider()
        Button(L("삭제…", "Delete…"), role: .destructive) { notes.askDelete = note.id }
    }
}

// One note open: title, body (the lines an AI wrote marked blue), and its history with Undo on each change.
private struct NoteEditor: View {
    let note: ChatNote
    @ObservedObject var notes: ChatNotes

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button(action: { notes.show(nil) }) { Label(L("목록", "Notes"), systemImage: "chevron.left") }.buttonStyle(.link)
                Spacer()
                if note.status != .archived {
                    Button(note.pinned ? L("핀 해제", "Unpin") : L("핀 고정", "Pin")) { notes.apply { $0.arrange(note.id, pinned: !note.pinned) } }
                    Menu(L("색: ", "Color: ") + NoteLook.name(note.tint)) {
                        ForEach(ChatNote.Tint.allCases, id: \.self) { tint in Button(NoteLook.name(tint)) { notes.apply { $0.arrange(note.id, tint: tint) } } }
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    Button((note.status == .done ? "✓ " : "") + L("완료", "Done")) { notes.apply { try $0.setStatus(note.id, note.status == .done ? .active : .done, by: nil) } }
                }
                Menu { NoteMenu(note: note, notes: notes) } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(L("노트 메뉴", "Note menu"))
            }
            .buttonStyle(.borderless).font(.system(size: 12)).foregroundColor(.secondary)
            .padding(.horizontal, 14).padding(.top, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    TextField(L("제목", "Title"), text: $notes.title).textFieldStyle(.plain).font(.system(size: 20, weight: .semibold))
                    Text(L("만든 이: ", "Made by: ") + (note.createdBy ?? L("나", "me")) + L(" · 마지막 수정: ", " · last change: ")
                         + (note.updatedBy ?? L("나", "me")) + " · " + NoteTime.short(note.updated) + (note.isPlan ? L(" · 코디네이터의 계획", " · the coordinator's plan") : ""))
                        .font(.system(size: 11.5)).foregroundColor(.secondary)
                    if let error = notes.error { Text(error).font(.system(size: 11)).foregroundColor(.red) }
                    HStack {
                        Spacer()
                        Button(notes.writing ? L("다 썼어요", "Done writing") : L("편집", "Edit")) { if notes.writing { notes.flush() }; notes.writing.toggle() }
                            .buttonStyle(.link).font(.system(size: 12))
                    }
                    if notes.writing {
                        TextEditor(text: $notes.text).font(.system(size: 13)).scrollContentBackground(.hidden)
                            .frame(minHeight: 180).padding(6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                            .accessibilityLabel(L("노트 내용", "Note text"))
                        Text("\(notes.text.count) / \(NoteBook.maxChars)").font(.system(size: 10.5)).foregroundColor(notes.text.count > NoteBook.maxChars ? .red : .secondary)
                    } else {
                        NoteLines(note: note).onTapGesture(count: 2) { notes.writing = true }
                    }
                    Divider().padding(.vertical, 6)
                    Text(L("변경 기록", "History")).font(.system(size: 13, weight: .semibold))
                    ForEach(note.history.reversed()) { change in
                        HStack(spacing: 10) {
                            WhoBadge(ai: change.by != nil).help(change.by ?? L("나", "Me"))
                            Text(NoteTime.short(change.at)).font(.system(size: 11.5)).foregroundColor(.secondary).monospacedDigit().frame(width: 52, alignment: .leading)
                            Text(change.summary).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                            Spacer()
                            Button(L("되돌리기", "Undo")) { notes.apply { try $0.undo(change.id, by: nil) } }
                                .buttonStyle(.link).font(.system(size: 12))
                                .help(change.before == nil ? L("이 노트를 보관함으로 보내요", "Sends this note to the archive") : L("이 변경 전으로 되돌려요. 되돌린 것도 기록에 남아요.", "Puts the note back as it was before this change. The undo is kept in the history too."))
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
            Text(L("파란 줄 = AI가 쓴 부분, 표시 없음 = 내가 쓴 부분. AI가 내 글을 고치려면 먼저 물어봐요.", "Blue lines = written by an AI, unmarked = yours. An AI asks before changing what you wrote."))
                .font(.system(size: 11)).foregroundColor(.secondary)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                .padding(.horizontal, 12).padding(.bottom, 10)
        }
    }
}

// The note's text line by line; a line an AI wrote has a blue bar and says who and when.
struct NoteLines: View {
    let note: ChatNote
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if note.text.isEmpty { Text(L("(비어 있어요 — 편집을 눌러 써 주세요)", "(empty — press Edit to write)")).foregroundColor(.secondary).font(.system(size: 13)) }
            ForEach(Array(note.text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                if let mark = note.mark(line) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(line).font(.system(size: 13)).textSelection(.enabled)
                        Spacer(minLength: 6)
                        Text("AI " + NoteTime.clock(mark.at)).font(.system(size: 10.5)).foregroundColor(Color(red: 0.45, green: 0.65, blue: 1)).help(mark.by)
                    }
                    .padding(.vertical, 5).padding(.leading, 10).padding(.trailing, 8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.blue.opacity(0.22)))
                    .overlay(alignment: .leading) { Rectangle().fill(Color.blue).frame(width: 3) }
                } else {
                    Text(line.isEmpty ? " " : line).font(.system(size: 13)).textSelection(.enabled).padding(.leading, 10).padding(.vertical, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Under an answer: what it wrote in the chat's notes, made by the app from the tool call (NoteWrite), with Open and Undo.
struct NoteWriteCard: View {
    let write: NoteWrite
    let open: () -> Void
    let undo: () -> Void

    var body: some View {
        let tint = write.kind == .plan ? Color.blue : write.kind == .asNew ? Color.orange : Color(red: 0.93, green: 0.76, blue: 0.18)
        VStack(alignment: .leading, spacing: 4) {
            Text(Self.headline(write)).font(.system(size: 12.5, weight: .medium))
            if let detail = Self.detail(write) { Text(detail).font(.system(size: 11.5)).foregroundColor(.secondary) }
            HStack(spacing: 14) {
                Button(L("열기 ›", "Open ›"), action: open).buttonStyle(.link)
                if write.undone == true { Text(L("되돌렸어요", "Undone")).foregroundColor(.secondary) }
                else { Button(L("되돌리기", "Undo"), action: undo).buttonStyle(.link) }
            }
            .font(.system(size: 12))
        }
        .padding(.leading, 14).padding(.trailing, 12).padding(.vertical, 8)
        .frame(maxWidth: 460, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
        .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 2).fill(tint).frame(width: 3).padding(.vertical, 2) }
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(tint.opacity(0.7), lineWidth: 1))
        .help(L("\(write.by)가 노트 도구로 쓴 것을 앱이 확인해 보여 줘요.", "The app shows what \(write.by) wrote with the note tools."))
    }

    static func headline(_ w: NoteWrite) -> String {
        switch w.kind {
        case .created: return L("노트에 저장했어요", "Saved to a note")
        case .appended: return L("기존 노트 「\(w.title)」에 \(w.lines)줄 이어 붙였어요", "Added \(w.lines) line(s) to the note \"\(w.title)\"")
        case .updated: return L("노트 「\(w.title)」를 고쳤어요", "Changed the note \"\(w.title)\"")
        case .plan: return L("「계획」 노트를 고쳤어요", "Updated the \"Plan\" note")
        case .asNew: return L("내 노트는 그대로 두고 새 노트로 저장했어요", "Kept your note; saved as a new note")
        }
    }
    static func detail(_ w: NoteWrite) -> String? {
        switch w.kind {
        case .created, .asNew: return "「\(w.title)」 · " + L("\(w.lines)줄 추가", "\(w.lines) line(s) added")
        case .plan, .updated: return w.lines > 0 ? L("\(w.lines)줄 바뀜", "\(w.lines) line(s) changed") : nil
        case .appended: return nil
        }
    }
}
