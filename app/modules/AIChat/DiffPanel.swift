import SwiftUI
import AILocalization
import AIProjects
import AIWorkspace

struct DiffTarget: Codable, Equatable {
    struct Order: Codable, Sendable, Equatable {
        let coordinator: UUID
        let id: Int
        let run: UUID
    }
    let root: String
    let source: DiffSource
    var label = ""
    var turns: [UUID] = []
    var order: Order?
    var sub: SubRoomLink?

    var title: String {
        let name: String
        switch source {
        case .turn(_, nil): name = L("답변 시작부터 현재까지", "Turn start to working tree")
        case .turn: name = L("답변 변경 사항", "Turn changes")
        case .twoTurns: name = L("두 답변 비교", "Compare two turns")
        case .orderRun: name = L("지시 시작부터 현재까지", "Order start to working tree")
        case .subRoom(_, let branch): name = L("작업 사본", "Copy") + " · " + branch
        case .workingTree: name = L("작업 폴더", "Working tree")
        case .commit(let sha): name = L("커밋", "Commit") + " " + String(sha.prefix(9))
        case .range(let a, let b): name = a + " → " + b
        }
        return label.isEmpty ? name : name + " · " + label
    }

    static func copy(_ tree: SubWork.Tree, order: Order? = nil, sub: SubRoomLink? = nil) -> Self {
        Self(root: tree.path, source: .subRoom(base: tree.base, branch: tree.branch), order: order, sub: sub)
    }
}

// A turn's endpoints are its backup's checkpoint refs (WorkspaceBackup.checkpointRuns: refs/ai-illuminati/<run>/start
// and /end; an older single stash ref is the start with no end). A legacy backup without a ref falls back to its recorded
// Git object (HEAD for a clean folder). Read off the UI thread, within this chat's backup directory only.
struct TurnDiff: Equatable, Sendable {
    let id: UUID
    let number: Int
    let root: String
    let start: String
    var end: String? = nil   // nil: compare the start with the working tree
    let summary: String

    struct Input: Equatable, Sendable {
        let room: UUID
        let roots: Set<String>
        let backups: [Backup]
        struct Backup: Equatable, Sendable {
            let id: UUID
            let number: Int
            let path: String
            let summary: String
        }

        init(_ chat: Conversation) {
            room = chat.id
            var paths = Set((chat.workspace?.roots ?? []).filter(\.directory).map(\.path))
            if let project = chat.workspace?.project, !project.isDocuments { paths.insert(project.root) }
            roots = paths
            backups = paths.isEmpty ? [] : chat.turns.enumerated().compactMap { i, turn in
                guard turn.status.isEmpty, let path = turn.backupPath else { return nil }
                let summary = String(turn.question.prefix(48)).replacingOccurrences(of: "\n", with: " ")
                return Backup(id: turn.id, number: i + 1, path: path, summary: summary)
            }
        }

        func read() -> [TurnDiff] {
            struct Metadata: Decodable { let gitStates: [String] }
            guard !roots.isEmpty else { return [] }
            let base = WorkspaceBackup.base.appendingPathComponent(room.uuidString).resolvingSymlinksInPath()
            let checkpoints = Dictionary(WorkspaceBackup.checkpointRuns(room: room).map { ($0.runID, $0.checkpoints) }, uniquingKeysWith: { a, _ in a })
            var turns: [TurnDiff] = []
            for backup in backups {
                let folder = URL(fileURLWithPath: backup.path).resolvingSymlinksInPath()
                guard let run = UUID(uuidString: folder.lastPathComponent), folder.deletingLastPathComponent().path == base.path,
                      let data = try? Data(contentsOf: folder.appendingPathComponent("complete.json"), options: .mappedIfSafe),
                      let saved = try? JSONDecoder().decode(Metadata.self, from: data) else { continue }
                for root in roots.sorted() {
                    if let point = checkpoints[run]?.first(where: { $0.root == root }) {
                        turns.append(TurnDiff(id: backup.id, number: backup.number, root: root, start: point.start, end: point.end, summary: backup.summary))
                        continue
                    }
                    let prefix = root + ": "
                    guard let state = saved.gitStates.first(where: { $0.hasPrefix(prefix) }) else { continue }
                    let sha = String(state.dropFirst(prefix.count))
                    guard [40, 64].contains(sha.count), sha.allSatisfy(\.isHexDigit) else { continue }
                    turns.append(TurnDiff(id: backup.id, number: backup.number, root: root, start: sha, summary: backup.summary))
                }
            }
            return turns
        }
    }
}

struct TurnDiffMenu: View {
    let turn: UUID
    let navigation: ChatNavigation
    let turns: [TurnDiff]

    var body: some View {
        let points = turns.filter { $0.id == turn }
        if let point = points.first, points.count == 1 {
            Button(L("변경 보기", "View diff")) { open(point) }.buttonStyle(.link)
        } else if !points.isEmpty {
            Menu(L("변경 보기", "View diff")) {
                ForEach(points, id: \.root) { point in Button(point.root) { open(point) } }
            }.menuStyle(.borderlessButton).fixedSize()
        }
    }

    // The turn's one ⋯ menu (ChatTurnView) takes these items: from this turn to the latest, or to any other turn of the same root.
    static func comparable(_ turn: UUID, _ turns: [TurnDiff]) -> [TurnDiff] {
        turns.filter { point in point.id == turn && turns.contains { $0.root == point.root && $0.id != turn } }
    }

    @ViewBuilder static func compareItems(_ turn: UUID, _ turns: [TurnDiff], navigation: ChatNavigation) -> some View {
        let targets = latest(from: turn, turns: turns)
        ForEach(targets, id: \.root) { target in
            Button(L("여기부터 비교", "Compare from here") + (targets.count > 1 ? " · " + target.root : "")) { navigation.showDiff(target) }
        }
        let points = comparable(turn, turns)
        ForEach(points, id: \.root) { point in
            Menu(L("두 답변 비교", "Compare two turns") + (points.count > 1 ? " · " + point.root : "")) {
                ForEach(turns.filter { $0.root == point.root && $0.id != turn }, id: \.id) { other in
                    Button("#\(other.number) · " + other.summary) {
                        navigation.showDiff(DiffTarget(root: point.root, source: compare(point, other),
                                                       label: "#\(point.number) → #\(other.number)", turns: [point.id, other.id]))
                    }
                }
            }
        }
    }

    private func open(_ point: TurnDiff) {
        navigation.showDiff(DiffTarget(root: point.root, source: .turn(start: point.start, end: point.end), label: "#\(point.number)", turns: [point.id]))
    }
    // "Compare from here": this turn against the latest turn of the same root.
    static func latest(from id: UUID, turns: [TurnDiff]) -> [DiffTarget] {
        turns.filter { $0.id == id }.compactMap { point in
            guard let latest = turns.last(where: { $0.root == point.root }), latest.number > point.number else { return nil }
            return DiffTarget(root: point.root, source: compare(point, latest),
                              label: "#\(point.number) → #\(latest.number)", turns: [id, latest.id])
        }
    }

    // The states after the two turns when both have an end checkpoint; otherwise (older backups) their starts, as before.
    static func compare(_ a: TurnDiff, _ b: TurnDiff) -> DiffSource {
        if let x = a.end, let y = b.end { return .twoTurns(x, y) }
        return .twoTurns(a.start, b.start)
    }
}

// Keep the large result out of Discussion. Selecting a file or opening a fold updates just this panel.
final class DiffPanelModel: ObservableObject {
    let target: DiffTarget
    static let page = 250
    enum Row {
        case header(String)
        case line(DiffLine)
        case gap(old: Int, new: Int, count: Int?)
    }
    @Published private(set) var files: [DiffFile]?
    @Published private(set) var error: String?
    @Published private(set) var selection: Int?
    @Published private(set) var rows: [Row] = []
    @Published private(set) var loadingContext = false
    @Published private(set) var contextError: String?
    private var limit = DiffPanelModel.page
    private var expanded: [Int: [DiffLine]] = [:]
    private var reachedEnd = false
    private var generation = UUID()
    private(set) var hasMore = false

    init(_ target: DiffTarget, fixture: ReviewDiff? = nil) {
        self.target = target
        if let fixture { display(fixture) }
    }

    @MainActor func load() async {
        guard files == nil else { return }
        error = nil
        let source = target.source, root = target.root
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try ReviewDiff.load(source, root: root)
            }.value
            if !Task.isCancelled { display(result) }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func display(_ diff: ReviewDiff) {
        files = diff.files
        if !diff.files.isEmpty { select(0) }
    }

    var file: DiffFile? { selection.flatMap { files?[$0] } }

    func select(_ index: Int) {
        guard files?.indices.contains(index) == true, selection != index else { return }
        generation = UUID()
        selection = index
        limit = Self.page
        expanded = [:]
        reachedEnd = false
        loadingContext = false
        contextError = nil
        rebuild()
    }

    // Never pin an old comment to unrelated code at the same line number.
    func inlineComments(_ notes: [ReviewNote]) -> [Int: [ReviewNote]] {
        guard !notes.isEmpty else { return [:] }
        var old = [Int: Int](), new = [Int: Int](), result = [Int: [ReviewNote]]()
        for (i, row) in rows.enumerated() {
            guard case .line(let line) = row else { continue }
            if let n = line.oldLine { old[n] = i }
            if let n = line.newLine { new[n] = i }
        }
        for note in notes {
            let index = note.side == .old ? old : new
            guard let start = index[note.lines.lowerBound], let end = index[note.lines.upperBound],
                  ReviewSelection(rows: rows, side: note.side, from: start, to: end)?.excerpt == note.excerpt else { continue }
            result[end, default: []].append(note)
        }
        return result
    }

    func more() {
        limit += Self.page
        rebuild()
    }

    @MainActor func reveal(old: Int, new: Int, count: Int?) async {
        guard let file, !loadingContext else { return }
        let token = generation, root = target.root
        let amount = min(count ?? Self.page, Self.page)
        loadingContext = true
        contextError = nil
        defer { if token == generation { loadingContext = false } }
        do {
            let lines = try await Task.detached(priority: .userInitiated) {
                try file.context(root: root, oldStart: old, newStart: new, count: amount)
            }.value
            guard token == generation else { return }
            if lines.count < amount { reachedEnd = true }
            expanded[old] = lines
            rebuild()
        } catch {
            if token == generation { contextError = error.localizedDescription }
        }
    }

    // Stop at the visible page, even when the patch has thousands of lines in one hunk.
    private func rebuild() {
        var result: [Row] = []
        var remaining = limit
        hasMore = false
        defer { rows = result }
        guard let file, !file.binary else { return }
        func gap(_ old: Int, _ new: Int, _ count: Int?) {
            var offset = 0
            while let lines = expanded[old + offset], !lines.isEmpty {
                result.append(contentsOf: lines.map(Row.line))
                offset += lines.count
            }
            if let count, offset >= count { return }
            if count == nil && reachedEnd { return }
            result.append(.gap(old: old + offset, new: new + offset, count: count.map { $0 - offset }))
        }
        var old = 1, new = 1
        for hunk in file.hunks {
            guard remaining > 0 else { hasMore = true; return }
            let skipped = hunk.oldStart - old
            if skipped > 0 && skipped == hunk.newStart - new { gap(old, new, skipped) }
            result.append(.header(hunk.header))
            for line in hunk.lines {
                guard remaining > 0 else { hasMore = true; return }
                result.append(.line(line))
                remaining -= 1
            }
            old = hunk.oldStart + hunk.oldCount
            new = hunk.newStart + hunk.newCount
        }
        // Three trailing context lines can hide more of the original file.
        if !file.truncated, let last = file.hunks.last, last.lines.suffix(3).count == 3,
           last.lines.suffix(3).allSatisfy({ $0.kind == .context }) { gap(old, new, nil) }
    }
}

struct DiffPanel: View {
    @ObservedObject var model: DiffPanelModel
    @ObservedObject var discussion: Discussion
    @StateObject private var state = CommentState()
    private final class CommentState: ObservableObject {
        @Published var selected: ReviewSelection?
        @Published var writing = false
        @Published var showNotes = false
        @Published var feedback: String?
        var frames: [Int: CGRect] = [:]
    }

    private var delivery: ReviewDelivery {
        ReviewDelivery(discussion: discussion, room: discussion.currentID, diff: model.target)
    }
    private var notes: [ReviewNote] {
        (discussion.current.reviewNotes ?? []).filter { model.target.matches($0.diff) }
    }

    private func clearSelection() { state.selected = nil; state.writing = false }

    private func send(_ path: String?) {
        state.feedback = delivery.send(path: path)
    }

    private var reviewBar: some View {
        let pending = notes.filter(\.pending)
        let target = delivery.destination
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button { state.showNotes.toggle() } label: {
                    Label("\(notes.count)", systemImage: "text.bubble")
                }.disabled(notes.isEmpty).help(L("검토 댓글", "Review comments"))
                    .popover(isPresented: $state.showNotes) {
                        ReviewList(discussion: discussion, room: discussion.currentID, diff: model.target)
                    }
                Group {
                    switch target {
                    case .chat: Text(L("이 채팅 입력창에 첨부", "Attach to this chat"))
                    case .order: Text(L("진행 중인 지시로", "To active order"))
                    case .coordinator: Text(L("코디네이터에게", "To coordinator"))
                    case .subRoom: Text(L("하위방으로", "To sub-room"))
                    case nil: Text(L("보낼 대상 없음", "Recipient unavailable"))
                    }
                }.foregroundStyle(.secondary)
                Spacer()
                Button(L("이 파일 보내기", "Send this file")) { if let path = model.file?.path { send(path) } }
                    .disabled(target == nil || !pending.contains { $0.path == model.file?.path })
                Button(L("미전송 모두 보내기", "Send all unsent")) { send(nil) }
                    .disabled(target == nil || pending.isEmpty)
            }.controlSize(.small)
            if let feedback = state.feedback { Text(feedback).foregroundColor(.red) }
        }.font(.callout).padding(.horizontal, 10).padding(.vertical, 6)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass").foregroundStyle(.secondary)
                Text(model.target.title).font(.headline).lineLimit(1).truncationMode(.middle).help(model.target.title)
                WindowDragRegion().frame(minWidth: 8, maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 12).frame(height: 40)
            Divider()
            reviewBar
            Divider()
            Group {
                if let files = model.files {
                    if files.isEmpty {
                        Text(L("변경된 파일이 없어요.", "No changed files.")).foregroundStyle(.secondary)
                    } else {
                        // Narrow (the panel's 340 to ~520pt), the file list becomes a menu above the patch.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 0) {
                                fileList(files).frame(width: 176)
                                Divider()
                                if let file = model.file { patch(file).id(model.selection) }
                            }
                            .frame(minWidth: 520)
                            VStack(spacing: 0) {
                                filePicker(files).padding(.horizontal, 10).padding(.vertical, 6)
                                Divider()
                                if let file = model.file { patch(file).id(model.selection) }
                            }
                        }
                    }
                } else if let error = model.error {
                    VStack(spacing: 10) {
                        Text(L("변경 사항을 불러올 수 없어요.", "Could not load changes.")).font(.headline)
                        ScrollView { Text(error).textSelection(.enabled).foregroundStyle(.secondary) }.frame(maxHeight: 120)
                        Button(L("다시 시도", "Retry")) { Task { await model.load() } }
                    }.padding()
                } else {
                    ProgressView(L("변경 사항 읽는 중…", "Loading changes…"))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task { await model.load() }
        .onChange(of: model.selection) { _ in clearSelection(); state.feedback = nil }
    }

    private func filePicker(_ files: [DiffFile]) -> some View {
        Picker(L("파일", "File"), selection: Binding(get: { model.selection }, set: { $0.map(model.select) })) {
            ForEach(files.indices, id: \.self) { index in Text(files[index].path).tag(Optional(index)) }
        }
        .labelsHidden().pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fileList(_ files: [DiffFile]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(files.indices, id: \.self) { index in
                    let file = files[index]
                    Button { model.select(index) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: file.path).lineLimit(2).truncationMode(.middle).help(file.path)
                            HStack(spacing: 5) {
                                Text(file.status.rawValue).fontWeight(.semibold)
                                if file.binary {
                                    Text(L("바이너리", "Binary"))
                                } else {
                                    Text("+\(file.added)").foregroundColor(Color(nsColor: .systemGreen))
                                    Text("−\(file.removed)").foregroundColor(Color(nsColor: .systemRed))
                                }
                                if file.truncated { Text(L("잘림", "Truncated")).foregroundColor(.orange) }
                            }.font(.caption).monospacedDigit()
                        }
                        .padding(7).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.accentColor.opacity(index == model.selection ? 0.17 : 0), in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.font(.system(size: 12)).padding(5)
        }
        .background(Color.primary.opacity(0.03))
    }

    private func patch(_ file: DiffFile) -> some View {
        let comments = model.inlineComments(notes.filter { $0.path == file.path })
        let target = delivery.destination
        return VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: (file.oldPath.map { $0 + " → " } ?? "") + file.path)
                .font(.system(size: 12, weight: .medium)).textSelection(.enabled).padding(9)
            Divider()
            if let error = model.contextError { Text(error).foregroundColor(.red).padding(8) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if file.binary { Text(L("바이너리 파일", "Binary file")).padding() }
                    else if file.hunks.isEmpty && !file.truncated { Text(L("텍스트 변경 없음", "No text changes")).padding() }
                    ForEach(model.rows.indices, id: \.self) { i in
                        row(model.rows[i], index: i, enabled: target != nil)
                        ForEach(comments[i] ?? []) { note in
                            ReviewCard(discussion: discussion, room: discussion.currentID, note: note)
                        }
                    }
                    if model.hasMore {
                        Button(L("더 보기", "Show more")) { model.more() }.padding(10)
                    } else if file.truncated {
                        Text(L("1 MB를 넘는 부분은 표시하지 않아요.", "Diff truncated at 1 MB.")).foregroundColor(.orange).padding(10)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                .coordinateSpace(name: "reviewLines")
                .onPreferenceChange(LinePositions.self) { state.frames = $0 }
            }
            if state.writing, let selected = state.selected, let target {
                Divider()
                ReviewEditor(title: "\(selected.side.rawValue) L\(selected.lines.lowerBound)–L\(selected.lines.upperBound)",
                             text: "", cancel: clearSelection) { text in
                    let note = ReviewNote(diff: model.target, path: file.path, side: selected.side, lines: selected.lines,
                                          excerpt: selected.excerpt, body: text, target: target)
                    discussion.change(discussion.currentID, save: true) { $0.reviewNotes = ($0.reviewNotes ?? []) + [note] }
                    clearSelection()
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func row(_ row: DiffPanelModel.Row, index: Int, enabled: Bool) -> some View {
        switch row {
        case .header(let text):
            Text(verbatim: text).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                .padding(6).frame(maxWidth: .infinity, alignment: .leading).background(Color.accentColor.opacity(0.09))
        case let .gap(old, new, count):
            Button {
                Task { await model.reveal(old: old, new: new, count: count) }
            } label: {
                Text(count.map { L("변경 없는 \($0)줄 · 더 보기", "\($0) unchanged lines · Show more") }
                     ?? L("변경 없는 줄 더 보기", "Show more unchanged lines"))
            }.disabled(model.loadingContext).buttonStyle(.link).font(.caption).padding(7)
        case .line(let line):
            DiffLineRow(line: line, selected: state.selected, enabled: enabled && !state.writing) { side, y, ended in
                let end = state.frames.first { $0.value.minY <= y && $0.value.maxY > y }?.key ?? index
                state.selected = ReviewSelection(rows: model.rows, side: side, from: index, to: end)
                if ended {
                    state.writing = state.selected != nil
                    state.feedback = state.selected == nil ? L("접힌 줄을 먼저 펼쳐 주세요.", "Expand folded lines first.") : nil
                }
            }
            .background(GeometryReader { proxy in
                Color.clear.preference(key: LinePositions.self, value: [index: proxy.frame(in: .named("reviewLines"))])
            })
        }
    }
}

// Wrapped lines and inline comments have variable heights. Track laid-out rows without
// publishing geometry back to the view on every scroll.
private struct LinePositions: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { _, latest in latest }
    }
}

private struct DiffLineRow: View {
    let line: DiffLine
    let selected: ReviewSelection?
    let enabled: Bool
    let drag: (ReviewNote.Side, CGFloat, Bool) -> Void

    var body: some View {
        let color: Color = line.kind == .add ? Color(nsColor: .systemGreen) : line.kind == .del ? Color(nsColor: .systemRed) : .clear
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            number(line.oldLine, .old)
            number(line.newLine, .new)
            Text(line.kind == .add ? "+" : line.kind == .del ? "−" : " ").foregroundColor(color)
            Text(verbatim: line.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.vertical, 1).padding(.trailing, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.14))
    }

    private func number(_ value: Int?, _ side: ReviewNote.Side) -> some View {
        let highlighted = selected?.side == side && value.map { selected?.lines.contains($0) == true } == true
        return Text(value.map { String($0) } ?? "").foregroundStyle(.secondary).font(.system(size: 10, design: .monospaced))
            .lineLimit(1).minimumScaleFactor(0.7).frame(width: 39, alignment: .trailing)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(highlighted ? 0.28 : 0))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("reviewLines"))
                .onChanged { drag(side, $0.location.y, false) }
                .onEnded { drag(side, $0.location.y, true) })
            .allowsHitTesting(value != nil && enabled)
            .help(L("줄 번호를 클릭하거나 드래그해 댓글 달기", "Click or drag line numbers to comment"))
    }
}
