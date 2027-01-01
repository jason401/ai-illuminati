import SwiftUI
import AILocalization
import AIProjects
import AIWorkspace

struct DiffTarget: Sendable {
    let root: String
    let source: DiffSource
    var label = ""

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

    static func copy(_ tree: SubWork.Tree) -> Self {
        Self(root: tree.path, source: .subRoom(base: tree.base, branch: tree.branch))
    }
}

// The backup's recorded Git object is HEAD for a clean legacy turn and the saved commit otherwise.
// Decode just that field off the UI thread, within this chat's backup directory.
struct TurnDiff: Equatable, Sendable {
    let id: UUID
    let number: Int
    let root: String
    let start: String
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
            var turns: [TurnDiff] = []
            for backup in backups {
                let folder = URL(fileURLWithPath: backup.path).resolvingSymlinksInPath()
                guard UUID(uuidString: folder.lastPathComponent) != nil, folder.deletingLastPathComponent().path == base.path,
                      let data = try? Data(contentsOf: folder.appendingPathComponent("complete.json"), options: .mappedIfSafe),
                      let saved = try? JSONDecoder().decode(Metadata.self, from: data) else { continue }
                for root in roots.sorted() {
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
    var compare = false

    var body: some View {
        let points = turns.filter { point in
            point.id == turn && (!compare || turns.contains { $0.root == point.root && $0.id != turn })
        }
        if !points.isEmpty {
            if compare {
                Menu {
                    ForEach(points, id: \.root) { point in
                        Menu(L("두 답변 비교", "Compare two turns") + (points.count > 1 ? " · " + point.root : "")) {
                            ForEach(turns.filter { $0.root == point.root && $0.id != turn }, id: \.id) { other in
                                Button("#\(other.number) · " + other.summary) {
                                    navigation.showDiff(DiffTarget(root: point.root, source: .twoTurns(point.start, other.start),
                                                                   label: "#\(point.number) → #\(other.number)"))
                                }
                            }
                        }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize().help(L("두 답변 비교", "Compare two turns"))
            } else if let point = points.first, points.count == 1 {
                Button(L("변경 보기", "View diff")) { open(point) }.buttonStyle(.link)
            } else {
                Menu(L("변경 보기", "View diff")) {
                    ForEach(points, id: \.root) { point in Button(point.root) { open(point) } }
                }.menuStyle(.borderlessButton).fixedSize()
            }
        }
    }

    private func open(_ point: TurnDiff) {
        navigation.showDiff(DiffTarget(root: point.root, source: .turn(start: point.start), label: "#\(point.number)"))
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
        let target = target
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try ReviewDiff.load(target.source, root: target.root)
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
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass").foregroundStyle(.secondary)
                Text(model.target.title).font(.headline).lineLimit(1).truncationMode(.middle).help(model.target.title)
                WindowDragRegion().frame(minWidth: 8, maxWidth: .infinity, maxHeight: .infinity)
                Button(action: close) { Image(systemName: "xmark").frame(width: 22, height: 22) }
                    .buttonStyle(.plainHit).help(L("비교 닫기", "Close diff"))
            }
            .padding(.horizontal, 12).frame(height: 40)
            Divider()
            Group {
                if let files = model.files {
                    if files.isEmpty {
                        Text(L("변경된 파일이 없어요.", "No changed files.")).foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 0) {
                            fileList(files).frame(width: 176)
                            Divider()
                            if let file = model.file { patch(file).id(model.selection) }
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
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: (file.oldPath.map { $0 + " → " } ?? "") + file.path)
                .font(.system(size: 12, weight: .medium)).textSelection(.enabled).padding(9)
            Divider()
            if let error = model.contextError { Text(error).foregroundColor(.red).padding(8) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if file.binary { Text(L("바이너리 파일", "Binary file")).padding() }
                    else if file.hunks.isEmpty && !file.truncated { Text(L("텍스트 변경 없음", "No text changes")).padding() }
                    ForEach(model.rows.indices, id: \.self) { i in
                        row(model.rows[i])
                    }
                    if model.hasMore {
                        Button(L("더 보기", "Show more")) { model.more() }.padding(10)
                    } else if file.truncated {
                        Text(L("1 MB를 넘는 부분은 표시하지 않아요.", "Diff truncated at 1 MB.")).foregroundColor(.orange).padding(10)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func row(_ row: DiffPanelModel.Row) -> some View {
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
            DiffLineRow(line: line)
        }
    }
}

private struct DiffLineRow: View {
    let line: DiffLine

    var body: some View {
        let color: Color = line.kind == .add ? Color(nsColor: .systemGreen) : line.kind == .del ? Color(nsColor: .systemRed) : .clear
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            number(line.oldLine)
            number(line.newLine)
            Text(line.kind == .add ? "+" : line.kind == .del ? "−" : " ").foregroundColor(color)
            Text(verbatim: line.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.vertical, 1).padding(.trailing, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.14))
    }

    private func number(_ value: Int?) -> some View {
        Text(value.map { String($0) } ?? "").foregroundStyle(.secondary).font(.system(size: 10, design: .monospaced))
            .lineLimit(1).minimumScaleFactor(0.7).frame(width: 39, alignment: .trailing)
    }
}
