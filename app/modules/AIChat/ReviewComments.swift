import SwiftUI
import AILocalization
import AIProjects

struct ReviewSelection: Equatable {
    let side: ReviewNote.Side
    let lines: ClosedRange<Int>
    let excerpt: String

    // The opposite side's additions/deletions can intervene. A fold cannot: its text is unknown.
    init?(rows: [DiffPanelModel.Row], side: ReviewNote.Side, from: Int, to: Int) {
        guard rows.indices.contains(from), rows.indices.contains(to) else { return nil }
        var first: Int?, last: Int?
        var text: [String] = []
        for index in min(from, to)...max(from, to) {
            switch rows[index] {
            case .gap: return nil
            case .header: continue
            case .line(let line):
                guard let n = side == .old ? line.oldLine : line.newLine else { continue }
                if let last, n != last + 1 { return nil }
                if first == nil { first = n }
                last = n
                text.append(line.text)
            }
        }
        guard let first, let last else { return nil }
        self.side = side
        lines = first...last
        excerpt = text.joined(separator: "\n")
    }
}

struct ReviewEditor: View {
    let title: String
    @StateObject private var draft: Draft
    private final class Draft: ObservableObject {
        @Published var text: String
        init(_ text: String) { self.text = text }
    }
    init(title: String, text: String, cancel: @escaping () -> Void, save: @escaping (String) -> Void) {
        self.title = title
        _draft = StateObject(wrappedValue: Draft(text))
        self.cancel = cancel
        self.save = save
    }
    let cancel: () -> Void
    let save: (String) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title).font(.caption).lineLimit(2).truncationMode(.middle)
            TextField(L("댓글", "Comment"), text: $draft.text, axis: .vertical)
                .lineLimit(2...6).textFieldStyle(.roundedBorder).focused($focused)
            HStack {
                Spacer()
                Button(L("취소", "Cancel"), action: cancel)
                Button(L("저장", "Save")) { save(draft.text) }
                    .disabled(draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.controlSize(.small)
        }.padding(8).onAppear { focused = true }
    }
}

private final class ReviewDisclosure: ObservableObject {
    @Published var shown = false
}

struct ReviewCard: View {
    let discussion: Discussion
    let room: UUID
    let note: ReviewNote
    var showExcerpt = false
    @StateObject private var edit = ReviewDisclosure()

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if showExcerpt {
                Text(verbatim: note.excerpt).font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if edit.shown && note.sentAt == nil {
                ReviewEditor(title: note.location, text: note.body, cancel: { edit.shown = false }) { text in
                    discussion.change(room, save: true) { chat in
                        chat.updateReviews([note.id]) { if $0.sentAt == nil { $0.body = text } }
                    }
                    edit.shown = false
                }
            } else {
                HStack {
                    Text(verbatim: note.location).lineLimit(1).truncationMode(.middle).help(note.location)
                    Spacer(minLength: 2)
                    if note.sentAt != nil {
                        Text(L("보냄", "Sent"))
                    } else {
                        if note.attached { Text(L("첨부됨", "Attached")) }
                        Button(L("수정", "Edit")) { edit.shown = true }
                        Button(L("삭제", "Delete")) {
                            discussion.change(room, save: true) { chat in
                                chat.reviewNotes?.removeAll { $0.id == note.id && $0.sentAt == nil }
                            }
                        }
                    }
                }.font(.caption).foregroundStyle(.secondary).buttonStyle(.link)
                Text(verbatim: note.body).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 7)).padding(4)
    }
}

// Also exposes notes whose lines have moved, disappeared or been folded since the last review.
struct ReviewList: View {
    @ObservedObject var discussion: Discussion
    let room: UUID
    var diff: DiffTarget?

    var body: some View {
        let chat = discussion.conversation(room)
        let notes = diff.map { target in (chat.reviewNotes ?? []).filter { target.matches($0.diff) } } ?? chat.attachedReviews
        ScrollView {
            LazyVStack {
                ForEach(notes) { note in
                    ReviewCard(discussion: discussion, room: room, note: note, showExcerpt: true)
                }
            }
        }.frame(width: 420, height: 320).padding(6)
    }
}

struct ReviewChip: View {
    @ObservedObject var discussion: Discussion
    @StateObject private var panel = ReviewDisclosure()

    var body: some View {
        let room = discussion.currentID, notes = discussion.current.attachedReviews
        HStack(spacing: 6) {
            Button { panel.shown.toggle() } label: {
                Label(L("검토 댓글 \(notes.count)개", "\(notes.count) review comments"), systemImage: "text.bubble")
            }.popover(isPresented: $panel.shown) { ReviewList(discussion: discussion, room: room) }
            Button {
                discussion.change(room, save: true) { chat in
                    chat.updateReviews(Set(notes.map(\.id))) { $0.attached = false }
                }
            } label: { Image(systemName: "xmark.circle.fill") }
            .help(L("첨부 해제 · 댓글은 유지", "Detach and keep comments"))
        }.font(.callout).buttonStyle(.plain).padding(.horizontal, 9).padding(.vertical, 5)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
    }
}
