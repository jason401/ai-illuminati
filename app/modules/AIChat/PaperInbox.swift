import Foundation
import AILocalization
import AIProjects

// [해석] sentences waiting for the author (paper plan ⑧, docs/PAPER_WORKFLOW.md): one inbox row per paper project with its
// first open sentence and Approve / Reject, on the Mac and on the iPhone. The marks live in the manuscript
// (PaperProject.decide writes [해석✓] or [해석✗]); this keeps only the last listing, made again after each answer in the
// paper's chats, at app start and after a decision.
final class PaperInbox: ObservableObject {
    static let shared = PaperInbox()
    struct Paper: Equatable {
        let root: String
        var room: UUID                                  // the chat it opens: the last one that answered in this paper
        var items: [PaperProject.Interpretation]
        var since: Date                                 // when it started waiting (the inbox's order)
        var id: UUID { Inbox.uuid("paper." + root) }
        var name: String { (root as NSString).lastPathComponent }
    }
    @Published private(set) var papers: [Paper] = []
    private let queue = DispatchQueue(label: "AIIlluminati.PaperInbox", qos: .utility)

    /// Lists the paper's open sentences again off the main thread (paper_check, up to a minute), then shows them.
    /// A listing that could not run keeps what was shown.
    func refresh(root: String, room: UUID, done: (() -> Void)? = nil) {
        queue.async {
            let items = PaperProject.isPaper(root) ? PaperProject.interpretations(root) : []
            DispatchQueue.main.async {
                defer { done?() }
                guard let items else { return }
                if let i = self.papers.firstIndex(where: { $0.root == root }) {
                    if items.isEmpty { self.papers.remove(at: i) } else { self.papers[i].items = items; self.papers[i].room = room }
                } else if !items.isEmpty {
                    self.papers.append(Paper(root: root, room: room, items: items, since: Date()))
                }
            }
        }
    }

    /// At app start: every paper project a chat works in, opened from its newest chat.
    func start(_ conversations: [Conversation]) {
        var seen = Set<String>()
        for chat in conversations.sorted(by: { $0.updatedAt > $1.updatedAt }) where chat.meetingOf == nil && chat.subOf == nil {
            guard let project = chat.workspace?.project, !project.isDocuments, !project.isFolderless,
                  seen.insert(project.root).inserted, PaperProject.isPaper(project.root) else { continue }
            refresh(root: project.root, room: chat.id)
        }
    }

    /// The author's Approve or Reject on the sentence a paper's row shows (`id`: that sentence). nil: no such sentence waits;
    /// "": done; otherwise why nothing changed. Refused while an answer works in that paper, so the AI's edit and this one never meet.
    func decide(_ id: UUID, approve: Bool, discussion d: Discussion) -> String? {
        guard let i = papers.firstIndex(where: { $0.items.first?.id == id }), let item = papers[i].items.first else { return nil }
        let paper = papers[i]
        if d.runningRooms.contains(where: { room in d.conversations.first { $0.id == room }?.workspace?.project?.root == paper.root }) {
            return L("AI가 이 논문에서 일하는 중이에요. 답이 끝난 뒤에 다시 눌러 주세요.", "An AI is working in this paper. Try again when its answer ends.")
        }
        let decision: PaperProject.Decision
        do { decision = try PaperProject.decide(item, approve: approve) } catch { return error.localizedDescription }
        // The next sentence shows at once; the listing is made again behind it (another sentence may have changed too).
        papers[i].items.removeFirst()
        if papers[i].items.isEmpty { papers.remove(at: i) }
        refresh(root: paper.root, room: paper.room)
        return decision == .changed ? L("그 사이 문장이 바뀌어서 표시를 바꾸지 않았어요. 목록을 다시 읽었어요.", "The sentence changed since, so its mark was left; the list was read again.") : ""
    }

    // The row's words, shared by the Mac panel and the phone.
    static func line(_ paper: Paper) -> String {
        let first = paper.items.first.map { $0.file + ":\($0.line)" } ?? ""
        return L("[해석] 승인 · \(paper.items.count)개 남음 · ", "[해석] approval · \(paper.items.count) left · ") + first
    }
    static func detail(_ item: PaperProject.Interpretation) -> String {
        item.shown.isEmpty ? L("(문장 없이 줄 앞에 있는 표시)", "(a mark at the start of the line)") : item.shown
    }
}
