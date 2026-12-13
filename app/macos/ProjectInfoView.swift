import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AILocalization
import AIWorkspace
import AIProjects
import AIChat

// A project folder's "Project info" (its TODOs sit beside it, ProjectTodoPanel): the Git repository, one list of the
// project's folders and files (the work folder ★, the others read or edited, or turned off; ProjectInfo.swift, every chat
// and TODO of it reads them), the links, and the folders linked to only one chat of it, which can be made the project's.

// The tab's typing and messages (an ObservableObject: this Mac's Command Line Tools cannot build SwiftUI's @State).
final class ProjectInfoDraft: ObservableObject {
    static let shared = ProjectInfoDraft()
    @Published var linkTitle = ""
    @Published var linkURL = ""
    @Published var error: String?
    @Published var dropping = false
    @Published var shownRules: Set<String> = []   // rules files opened on the tab
}

struct ProjectInfoView: View {
    @ObservedObject var discussion: Discussion
    let project: String   // SidebarProjects.key
    @ObservedObject private var store = ProjectInfoStore.shared
    @ObservedObject private var todos = TodoStore.shared
    @ObservedObject private var draft = ProjectInfoDraft.shared
    @ObservedObject private var permissions = PermissionRules.shared

    private var group: ProjectGroup? {
        SidebarProjects.group(discussion.listedConversations.filter(\.hasContent), todo: todos.snapshot, pinned: [], names: store.names).projects.first { $0.id == project }
    }
    private var info: ProjectInfo { store.snapshot.projects[project] ?? ProjectInfo() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                let group = self.group
                header(group)
                if let why = draft.error ?? store.saveError { Text(why).font(.system(size: 12)).foregroundColor(.red) }
                if let group, group.bindings.first?.isFolderless != true { repository(group); rules(group) }
                if let root = group?.bindings.first.flatMap({ $0.isDocuments || $0.isFolderless ? nil : $0.root }), PaperProject.isPaper(root) {
                    PaperStatusSection(root: root)
                }
                if let group { allowedRules(group.bindings) }
                // Where the project works and what it reads or edits beside it; the AIs' notes after, folded until opened.
                folders(group)
                links
                ProjectMemorySection(discussion: discussion, project: project)
                if let group { chatOnly(group); ProjectLockSection(discussion: discussion, group: group) }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 28).padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .onAppear { draft.error = nil }
    }

    private func header(_ group: ProjectGroup?) -> some View {
        let left = todos.snapshot.items.filter { (group?.lists ?? []).contains($0.listID) && $0.state != .done && $0.state != .cancelled }.count
        let chats = group?.chats.count ?? 0
        let name = group?.name ?? store.names[project] ?? (project as NSString).lastPathComponent
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(name).font(.system(size: 22, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                    .onTapGesture(count: 2) { rename(name) }
                    .help(L("두 번 눌러 이름 바꾸기", "Double-click to rename"))
                Button(action: { rename(name) }) { Image(systemName: "pencil").font(.system(size: 12)).frame(width: 22, height: 22) }
                    .buttonStyle(.plainHit).foregroundColor(.secondary)
                    .help(L("프로젝트 이름 바꾸기 (폴더 이름은 그대로)", "Rename the project (the folder keeps its name)"))
            }
            HStack(spacing: 6) {
                Text(L("대화 \(chats)개", "\(chats) chats"))
                Text("·")
                Button(L("남은 할 일 \(left)개", "\(left) TODOs left")) { discussion.showTodoPanel(true) }.buttonStyle(.link)
            }
            .font(.system(size: 12)).foregroundColor(.secondary)
        }
    }

    private func allowedRules(_ bindings: [ProjectBinding]) -> some View {
        let result = Result { try permissions.entries(project: bindings) }
        let dateFormat = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: AppLanguage.current.locale)
        return section(L("허용한 명령·도메인", "Allowed commands and domains"), systemImage: "checkmark.shield") {
            switch result {
            case .success(let entries) where entries.isEmpty:
                Text(L("이 프로젝트에 저장된 허용 규칙이 없어요.", "This project has no saved permission rules."))
                    .font(.system(size: 12)).foregroundColor(.secondary)
            case .success(let entries):
                ForEach(entries, id: \.rule) { entry in
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: entry.rule).font(.system(size: 12, design: .monospaced))
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            let date = entry.savedAt?.formatted(dateFormat) ?? L("저장 날짜 없음", "Date unavailable")
                            Text(verbatim: [date, entry.card].compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 11)).foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Button { revokeRule(entry.rule, in: bindings) } label: {
                            Image(systemName: "trash").font(.system(size: 12)).frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plainHit).foregroundColor(.secondary)
                        .help(L("규칙 삭제", "Remove rule"))
                        .accessibilityLabel(L("규칙 삭제: \(entry.rule)", "Remove rule: \(entry.rule)"))
                    }
                }
                Button(L("모두 지우기", "Clear all")) { revokeRule(nil, in: bindings) }
                    .buttonStyle(.link).font(.system(size: 12))
            case .failure(let error):
                Text(error.localizedDescription).font(.system(size: 12)).foregroundColor(.red)
            }
        }
    }

    private func revokeRule(_ rule: String?, in bindings: [ProjectBinding]) {
        if rule == nil {
            let alert = NSAlert()
            alert.messageText = L("이 프로젝트의 허용 규칙을 모두 지울까요?", "Clear all permission rules for this project?")
            alert.addButton(withTitle: L("취소", "Cancel"))
            alert.addButton(withTitle: L("모두 지우기", "Clear all"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        do { try permissions.revoke(rule, project: bindings); draft.error = nil }
        catch { draft.error = error.localizedDescription }
    }

    private func rename(_ current: String) {
        if let why = Self.askName(project, current: current) { draft.error = why } else { draft.error = nil }
    }

    // Asks for the project's name in the sidebar and on its tabs; only the shown name changes, not the folder on disk.
    // An empty name gives it back its TODO list's or folder's name. From the sidebar, a failure shows in an alert.
    static func rename(_ project: String, current: String) {
        guard let why = askName(project, current: current) else { return }
        let alert = NSAlert()
        alert.messageText = why
        alert.runModal()
    }
    private static func askName(_ project: String, current: String) -> String? {
        let alert = NSAlert()
        alert.messageText = L("프로젝트 이름 바꾸기", "Rename project")
        alert.informativeText = L("사이드바와 보드에 보이는 이름만 바뀌어요. 폴더 이름은 그대로예요. 비우면 원래 이름으로 돌아가요.",
                                  "Only the name in the sidebar and on the board changes; the folder keeps its name. Leave it empty for the original name.")
        let field = NSTextField(string: current)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: L("바꾸기", "Rename"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        do { try ProjectInfoStore.shared.rename(project, to: field.stringValue); return nil } catch { return error.localizedDescription }
    }

    // MARK: Git repository

    private func repository(_ group: ProjectGroup) -> some View {
        let documents = group.bindings.first?.isDocuments == true
        return section(documents ? L("문서 폴더 (Git 없음)", "Documents folder (no Git)") : L("Git 저장소", "Git repository"),
                       systemImage: documents ? "doc.on.doc" : "arrow.triangle.branch") {
            if documents {
                Text(L("글·그림·슬라이드를 함께 다루는 문서 프로젝트예요. AI가 답할 때마다 이 폴더를 먼저 백업해서 되돌릴 수 있어요 (클라우드에만 있는 파일은 빼고).",
                       "A documents project for text, figures and slides together. The folder is backed up before each answer so it can be undone (not files only in the cloud)."))
                    .font(.system(size: 12)).foregroundColor(.secondary)
            }
            ForEach(group.bindings, id: \.root) { binding in
                VStack(alignment: .leading, spacing: 4) {
                    // The work folder itself is the ★ row of "Folders and files"; its worktrees show here.
                    if binding.root != group.bindings.first?.root {
                        pathRow(binding.root, directory: true, note: L("워크트리", "Worktree")) { EmptyView() }
                    }
                    if !binding.remoteURL.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "globe").font(.system(size: 11)).foregroundColor(.secondary).frame(width: 18)
                            Text((binding.remote.isEmpty ? "" : binding.remote + " · ") + ProjectInfoStore.shownRemote(binding.remoteURL))
                                .font(.system(size: 12)).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            Spacer(minLength: 6)
                            if let web = ProjectInfoStore.webURL(binding.remoteURL) {
                                Button(L("웹에서 열기", "Open on the web")) { NSWorkspace.shared.open(web) }.buttonStyle(.link).font(.system(size: 12))
                            }
                        }
                    }
                }
            }
            if !documents, let binding = group.bindings.first { GitBranchesView(binding: binding, room: group.chats.first?.id ?? group.todoRooms.first?.id ?? discussion.currentID) }
            HStack(spacing: 8) {
                Button(L("작업 폴더 연결 끊기…", "Disconnect work folder…")) { discussion.disconnectProjectFolder(group.id, name: group.name) }
                Text(L("채팅·TODO는 남기고 폴더 없는 프로젝트로 바꿔요 (파일은 그대로)", "Keeps the chats and TODOs as a folderless project (the files stay)"))
                    .font(.system(size: 11)).foregroundColor(.secondary)
            }
        }
    }

    // MARK: Rules for the AIs

    // AGENTS.md / CLAUDE.md at the project's root, the rules every answer of this project gets.
    private func rules(_ group: ProjectGroup) -> some View {
        let parts = group.bindings.first.map { ProjectRules.read(root: $0.root).parts } ?? []
        return section(L("AI 작업 규칙", "Rules for the AIs"), systemImage: "list.bullet.rectangle") {
            Text(parts.isEmpty
                 ? L("프로젝트 폴더에 AGENTS.md나 CLAUDE.md를 두면 AI가 답할 때마다 읽어요.", "Put an AGENTS.md or CLAUDE.md in the project folder and the AIs read it with every answer.")
                 : L("AI가 이 프로젝트에서 답할 때마다 읽는 파일이에요.", "The AIs read these with every answer in this project."))
                .font(.system(size: 12)).foregroundColor(.secondary)
            ForEach(parts, id: \.file.path) { part in
                let file = part.file, shown = draft.shownRules.contains(file.path)
                VStack(alignment: .leading, spacing: 6) {
                    pathRow(file.path, directory: false, note: ProjectRules.note(part)) {
                        Button(shown ? L("접기", "Hide") : L("보기", "Show")) {
                            if shown { draft.shownRules.remove(file.path) } else { draft.shownRules.insert(file.path) }
                        }.controlSize(.small)
                        Button(L("열기", "Open")) { NSWorkspace.shared.open(file) }.controlSize(.small)
                            .help(L("기본 편집기에서 열기", "Open in the default editor"))
                    }
                    if shown {
                        ScrollView {
                            Text(ProjectRules.preview(part)).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        }
                        .frame(maxHeight: 320)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    // MARK: Folders and files

    // One row of the list: the work folder (★), a folder or file the AIs read (or edit), or a folder turned off.
    private struct FolderLine: Identifiable {
        enum Kind { case work, read, off }
        let path: String, directory: Bool, kind: Kind, writable: Bool
        var id: String { path }
    }

    // The project works in its ★ folder (read and edit, always; Git work goes through commits and the review). Every chat
    // and TODO of it also reads the folders and files with 👁 on, and edits the plain folders with ✏️ on (backed up before
    // each answer). Folders with 👁 off are read by no AI; the other work folders wait among them to switch to.
    private func folders(_ group: ProjectGroup?) -> some View {
        let (active, others) = discussion.workFolders(project)
        let lines = (active.map { [FolderLine(path: $0, directory: true, kind: .work, writable: true)] } ?? [])
            + info.folders.filter { $0.path != active }.map { FolderLine(path: $0.path, directory: $0.directory, kind: .read, writable: $0.writable == true) }
            + others.filter { path in !info.folders.contains { $0.path == path } }.map { FolderLine(path: $0, directory: true, kind: .off, writable: false) }
        return section(L("폴더·파일", "Folders and files"), systemImage: "folder") {
            Text(active == nil
                 ? L("이 프로젝트의 모든 대화와 TODO에서 AI가 읽는 폴더와 파일이에요. 폴더마다 읽기·수정을 켜고 꺼요.",
                     "Every chat and TODO of this project reads these folders and files. Turn reading and editing on or off per folder.")
                 : L("★ 작업 폴더에서 일하고, 나머지는 폴더마다 읽기·수정을 켜고 꺼요.", "The project works in the ★ work folder; turn reading and editing on or off for the others."))
                .font(.system(size: 12)).foregroundColor(.secondary)
            if !lines.isEmpty {
                HStack(spacing: 6) {
                    Spacer()
                    Text(L("읽기", "Read")).frame(width: 28)
                    Text(L("수정", "Edit")).frame(width: 28)
                    Color.clear.frame(width: 28, height: 1)
                }
                .font(.system(size: 11)).foregroundColor(.secondary).padding(.horizontal, 8).padding(.bottom, -4)
            }
            ForEach(lines) { line in folderRow(line, group: group, workRoot: active) }
            HStack(spacing: 8) {
                Button(L("폴더·파일 추가…", "Add folders or files…")) { addFolders(choose()) }
                Text(L("Finder에서 끌어다 놓아도 돼요", "or drop them from Finder")).font(.system(size: 11)).foregroundColor(.secondary)
            }
            Text(L("수정 켠 폴더는 답 전에 자동 백업 · Git 폴더와 파일은 읽기만 (Git 폴더를 고치려면 ⋯ → 작업 폴더로 쓰기) · 하위방은 늘 읽기만",
                   "Edited folders are backed up before each answer · Git folders and files are read only (to change a Git folder: ⋯ → Use as work folder) · sub-rooms only read"))
                .font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(6)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 2).opacity(draft.dropping ? 1 : 0))
        .padding(-6)   // the drop outline sits around the section; its title lines up with the others
        .onDrop(of: [UTType.fileURL], isTargeted: $draft.dropping) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, url.isFileURL else { return }
                    DispatchQueue.main.async { addFolders([url]) }
                }
            }
            return !providers.isEmpty
        }
    }

    private func folderRow(_ line: FolderLine, group: ProjectGroup?, workRoot: String?) -> some View {
        let exists = FileManager.default.fileExists(atPath: line.path), work = line.kind == .work, off = line.kind == .off
        let documents = work && group?.bindings.first?.isDocuments == true
        let git = work ? !documents : line.directory && exists && ProjectInfoStore.isGit(line.path)
        let badge = !line.directory ? L("파일", "File") : git ? "Git" : documents ? L("문서", "Documents") : L("폴더", "Folder")
        return HStack(spacing: 6) {
            Image(systemName: work ? "star.fill" : line.directory ? "folder" : "doc").font(.system(size: 12))
                .foregroundColor(work ? .accentColor : .secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text((line.path as NSString).lastPathComponent).font(.system(size: 13)).lineLimit(1)
                    Text(badge).font(.system(size: 10, weight: .medium)).padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.primary.opacity(0.08), in: Capsule()).foregroundColor(.secondary)
                    if work { Text(L("작업 폴더", "Work folder")).font(.system(size: 11)).foregroundColor(.accentColor) }
                    if !exists { Text(L("없음", "Missing")).font(.system(size: 11, weight: .medium)).foregroundColor(.red) }
                }
                Text((line.path as NSString).abbreviatingWithTildeInPath + (off ? L(" · 읽기 끔", " · reading off") : ""))
                    .font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            .opacity(exists && !off ? 1 : 0.55)
            Spacer(minLength: 6)
            readButton(line)
            editButton(line, git: git, workRoot: workRoot)
            folderMenu(line, group: group, exists: exists)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(work ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(work ? 0.5 : 0), lineWidth: 1))
    }

    private func readButton(_ line: FolderLine) -> some View {
        let on = line.kind != .off
        return Button(action: {
            switch line.kind {
            case .work: draft.error = L("작업 폴더는 늘 읽어요.", "The work folder is always read.")
            case .read where !line.directory: draft.error = L("파일은 읽기를 끌 수 없어요. 필요 없으면 ⋯ → 목록에서 빼기를 눌러 주세요.", "A file cannot be turned off. Use ⋯ → Remove from the list instead.")
            case .read: act { try store.setRead(line.path, false, in: project) }
            case .off: act { try store.setRead(line.path, true, in: project) }
            }
        }) {
            Image(systemName: on ? "eye" : "eye.slash").font(.system(size: 12))
                .foregroundColor(line.kind == .work ? .accentColor : .secondary.opacity(on ? 0.9 : 0.6)).frame(width: 28, height: 24)
        }
        .buttonStyle(.plainHit)
        .help(line.kind == .work ? L("작업 폴더: 늘 읽어요", "Work folder: always read")
              : on ? L("읽기 켬: 이 프로젝트의 AI가 읽어요. 눌러서 끄기", "Read: this project's AIs read it. Click to turn off")
              : L("읽기 끔: 어떤 AI도 못 봐요. 눌러서 켜기", "Not read: no AI sees it. Click to turn on"))
        .accessibilityLabel(on ? L("읽기 끄기", "Turn reading off") : L("읽기 켜기", "Turn reading on"))
    }

    @ViewBuilder
    private func editButton(_ line: FolderLine, git: Bool, workRoot: String?) -> some View {
        if !line.directory {
            Text("—").font(.system(size: 12)).foregroundColor(.secondary.opacity(0.6)).frame(width: 28, height: 24)
                .help(L("파일은 읽기만 해요", "Files are read only"))
        } else {
            let on = line.writable, locked = git || line.kind == .off
            Button(action: {
                switch line.kind {
                case .work: draft.error = L("작업 폴더는 늘 수정해요 (Git이면 커밋·검수, 문서 폴더면 답 전에 백업).", "The work folder is always edited (Git: commits and review; documents: backed up before each answer).")
                case .off: draft.error = L("읽기를 먼저 켜 주세요.", "Turn reading on first.")
                case .read: act { try store.setWritable(line.path, !on, in: project, workRoot: workRoot) }
                }
            }) {
                Image(systemName: on ? "pencil" : locked ? "lock" : "pencil.slash").font(.system(size: 12, weight: .medium))
                    .foregroundColor(on ? .accentColor : .secondary.opacity(locked ? 0.45 : 0.6)).frame(width: 28, height: 24)
            }
            .buttonStyle(.plainHit)
            .help(line.kind == .work ? L("작업 폴더: 늘 수정해요", "Work folder: always edited")
                  : git ? L("Git 폴더는 읽기만 해요. 고치려면 ⋯ → 작업 폴더로 쓰기", "Git folders are read only. To change one: ⋯ → Use as work folder")
                  : on ? L("수정 켬: AI가 고치고 만들고 지울 수 있어요 (답 전에 자동 백업, Git 밖이라 커밋 안 됨). 눌러서 읽기만", "Edit: the AIs may edit, create and delete (backed up before each answer; outside Git, so not committed). Click for read only")
                  : L("읽기만: AI가 고칠 수 없어요. 눌러서 수정 켜기", "Read only: the AIs cannot change it. Click to allow editing"))
            .accessibilityLabel(on ? L("읽기만으로", "Make read only") : L("수정 켜기", "Allow editing"))
        }
    }

    private func folderMenu(_ line: FolderLine, group: ProjectGroup?, exists: Bool) -> some View {
        Menu {
            if line.kind != .work, line.directory, let group {
                Button(L("작업 폴더로 쓰기…", "Use as work folder…")) { discussion.useWorkFolder(group.id, path: line.path, name: group.name) }
            }
            if exists {
                Button(L("Finder에서 보기", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: line.path)]) }
            }
            if line.kind != .work {
                Button(L("목록에서 빼기 (파일은 그대로)", "Remove from the list (the files stay)")) {
                    act { if line.kind == .off { try discussion.removeWorkFolder(project, path: line.path) } else { try store.removeFolder(line.path, from: project) } }
                }
            }
        } label: { Image(systemName: "ellipsis") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(width: 28, height: 24)
    }

    private func choose() -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.message = L("이 프로젝트의 모든 대화가 읽을 폴더나 파일", "Folders or files every chat of this project may read")
        return panel.runModal() == .OK ? panel.urls : []
    }

    private func addFolders(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        act {
            let before = info.folders.count, active = discussion.workFolders(project).active
            // The work folder is the ★ row already.
            let urls = urls.filter { $0.resolvingSymlinksInPath().standardizedFileURL.path != active }
            try store.addFolders(urls, to: project)
            if before + urls.count > ProjectInfoStore.maxFolders, store.snapshot.projects[project]?.folders.count == ProjectInfoStore.maxFolders {
                draft.error = L("프로젝트에는 폴더·파일을 \(ProjectInfoStore.maxFolders)개까지 넣을 수 있어요.", "A project keeps up to \(ProjectInfoStore.maxFolders) folders and files.")
            }
        }
    }

    // MARK: Links

    private var links: some View {
        section(L("링크", "Links"), systemImage: "link") {
            ForEach(info.links) { link in
                HStack(spacing: 6) {
                    Image(systemName: "link").font(.system(size: 11)).foregroundColor(.secondary).frame(width: 18)
                    Button(link.title) { if let url = URL(string: link.url) { NSWorkspace.shared.open(url) } }
                        .buttonStyle(.link).font(.system(size: 13)).lineLimit(1)
                    Text(link.url).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer(minLength: 6)
                    Button(action: { act { try store.removeLink(link.id, from: project) } }) {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plainHit).foregroundColor(.secondary)
                    .help(L("링크 빼기", "Remove the link"))
                }
            }
            HStack(spacing: 8) {
                TextField(L("이름 (예: 디자인 문서)", "Name (e.g. design doc)"), text: $draft.linkTitle).textFieldStyle(.roundedBorder).frame(width: 180)
                TextField("https://…", text: $draft.linkURL).textFieldStyle(.roundedBorder).onSubmit(addLink)
                Button(L("추가", "Add"), action: addLink).disabled(draft.linkURL.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text(L("AI에게도 이 프로젝트의 링크로 알려 줘요.", "The AIs of this project are told about these links too."))
                .font(.system(size: 11)).foregroundColor(.secondary)
        }
    }

    private func addLink() {
        act { try store.addLink(title: draft.linkTitle, url: draft.linkURL, to: project); draft.linkTitle = ""; draft.linkURL = "" }
    }

    // MARK: Linked to one chat only

    // Folders and files linked to a chat of this project that the project itself does not keep yet.
    private func chatOnly(_ group: ProjectGroup) -> some View {
        let own = Set(group.bindings.map(\.root)).union(info.folders.map(\.path))
        var found: [(root: WorkspaceRoot, chats: [String])] = []
        for chat in group.chats + group.todoRooms {
            for root in chat.workspace?.roots ?? [] where !own.contains(root.path) {
                if let i = found.firstIndex(where: { $0.root.path == root.path }) { found[i].chats.append(chat.title) }
                else { found.append((root, [chat.title])) }
            }
        }
        return Group {
            if !found.isEmpty {
                section(L("대화에만 연결된 자료", "Linked to one chat only"), systemImage: "bubble.left") {
                    Text(L("이 프로젝트의 어떤 대화에만 붙어 있는 폴더·파일이에요. [공통으로]를 누르면 위 목록에 들어가서 모든 대화가 읽어요.",
                           "These are linked to a chat of this project only. Press [Share] to add them to the list above, and every chat can read them."))
                        .font(.system(size: 12)).foregroundColor(.secondary)
                    ForEach(found, id: \.root.path) { entry in
                        pathRow(entry.root.path, directory: entry.root.directory, note: entry.chats.prefix(2).joined(separator: ", ") + (entry.chats.count > 2 ? " …" : "")) {
                            Button(L("공통으로", "Share")) { addFolders([URL(fileURLWithPath: entry.root.path)]) }.controlSize(.small)
                                .help(L("이 프로젝트의 폴더·파일 목록에 읽기로 넣기 (대화의 연결은 그대로)", "Add it to the project's folders and files, read only (the chat keeps its link)"))
                        }
                    }
                }
            }
        }
    }

    // MARK: Pieces

    private func section<Content: View>(_ title: String, systemImage: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage).font(.system(size: 15, weight: .semibold))
            content()
        }
    }

    private func pathRow<Trailing: View>(_ path: String, directory: Bool, note: String?, @ViewBuilder trailing: () -> Trailing) -> some View {
        let exists = FileManager.default.fileExists(atPath: path)
        return HStack(spacing: 6) {
            Image(systemName: directory ? "folder" : "doc").font(.system(size: 12)).foregroundColor(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text((path as NSString).lastPathComponent).font(.system(size: 13)).lineLimit(1)
                    if let note, !note.isEmpty { Text(note).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1) }
                    if !exists { Text(L("없음", "Missing")).font(.system(size: 11, weight: .medium)).foregroundColor(.red) }
                }
                Text((path as NSString).abbreviatingWithTildeInPath).font(.system(size: 11)).foregroundColor(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            .opacity(exists ? 1 : 0.6)
            Spacer(minLength: 6)
            if exists {
                Button(action: { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).frame(width: 22, height: 22)
                }
                .buttonStyle(.plainHit).foregroundColor(.secondary)
                .help(L("Finder에서 보기", "Show in Finder"))
            }
            trailing()
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func act(_ change: () throws -> Void) {
        do { draft.error = nil; try change() } catch { draft.error = error.localizedDescription }
    }
}

// Branch overview and approval-backed stable publishing from the project screen.
struct GitBranchesView: View {
    let binding: ProjectBinding
    let room: UUID
    @ObservedObject private var approvals = ProjectCenter.shared
    @ObservedObject private var store = GitBranchStore.shared

    var body: some View {
        let report = store.reports[binding.root], busy = store.busy.contains(binding.root)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let report, let line = GitBranches.summary(report) {
                    Image(systemName: report.pending.map { $0.ahead > 0 } == true ? "clock" : "checkmark.circle")
                        .font(.system(size: 12)).foregroundColor(report.pending.map { $0.ahead > 0 } == true ? .orange : .green)
                    Text(line).font(.system(size: 12, weight: .medium))
                } else {
                    Text(report == nil ? L("브랜치 읽는 중…", "Reading branches…") : L("브랜치", "Branches")).font(.system(size: 12, weight: .medium))
                }
                Spacer(minLength: 6)
                if busy { ProgressView().controlSize(.small).frame(width: 22, height: 22) }
                Text(Self.checked(report?.fetched)).font(.system(size: 11)).foregroundColor(.secondary)
                Button(action: { store.load(binding, fetch: true) }) {
                    Image(systemName: "arrow.clockwise").font(.system(size: 11)).frame(width: 22, height: 22)
                }
                .buttonStyle(.plainHit).foregroundColor(.secondary).disabled(busy)
                .help(L("origin에서 새로 가져오기 (git fetch)", "Fetch from origin (git fetch)"))
            }
            if let why = report?.error { Text(why).font(.system(size: 11)).foregroundColor(.orange) }
            if let offer = store.offers[binding.root] { pullOffer(offer) }
            if let message = store.pullMessages[binding.root] {
                Text(message).font(.system(size: 11)).textSelection(.enabled)
            }
            if let report, let flow = GitBranches.flow(report) { Text(flow).font(.system(size: 11)).foregroundColor(.secondary) }
            HStack(spacing: 8) {
                Button(L("stable 배포…", "Publish stable…")) { store.publish(binding, room: room) }
                    .disabled(busy || store.publishing.contains(binding.root) || report == nil || report?.rows.first(where: { !$0.remote && $0.branch == "main" })?.stable == GitCounts(ahead: 0, behind: 0))
                if store.publishing.contains(binding.root) { ProgressView().controlSize(.small) }
                Text(L("main의 변경을 확인한 뒤 승인하면 배포해요.", "Review and approve the changes from main to publish."))
                    .font(.system(size: 11)).foregroundColor(.secondary)
            }
            if let message = store.publishMessages[binding.root] {
                Text(message).font(.system(size: 11)).textSelection(.enabled)
            }
            ForEach(approvals.requests.filter {
                $0.room == store.publishRooms[binding.root] && $0.title == "stable 배포 / Publish stable" && $0.detail.hasPrefix(binding.root + "\n")
            }) { request in
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("stable 배포 승인", "Approve stable publish")).font(.system(size: 12, weight: .semibold))
                    ScrollView {
                        Text(request.detail).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 220)
                    HStack {
                        Button(L("승인하고 배포", "Approve and publish")) { approvals.decide(request.id, allow: true) }
                        Button(L("취소", "Cancel")) { approvals.decide(request.id, allow: false) }
                    }
                }.padding(10).background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
            let lines = report.map(GitBranches.lines) ?? []
            ForEach(GitBranches.main(lines)) { line in mainLine(line) }
            ForEach(GitBranches.groups(lines)) { group in groupLine(group) }
            if let hidden = report?.hidden, hidden > 0 {
                Text(L("브랜치가 너무 많아 \(hidden)개는 읽지 않았어요", "\(hidden) more branches not read (too many)")).font(.system(size: 11)).foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        // Local values are read again every time it is shown (commits or checkouts since); the old ones stay meanwhile.
        .onAppear { DispatchQueue.main.async { store.load(binding) } }
    }

    // After a refresh: pull main with one press, or why it cannot (dirty, diverged, another branch checked out).
    private func pullOffer(_ offer: GitBranches.PullOffer) -> some View {
        let pulling = store.pulling.contains(binding.root)
        var canPull = false
        if case .pull = offer { canPull = true }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: canPull ? "arrow.down.circle" : "exclamationmark.triangle").font(.system(size: 12)).foregroundColor(canPull ? .accentColor : .orange)
                Text(GitBranches.offerText(offer)).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if canPull {
                    Button(L("main 받기 (git pull)", "Pull main (git pull)")) { store.pull(binding) }.disabled(pulling)
                    if pulling { ProgressView().controlSize(.small) }
                }
                Button(canPull ? L("나중에", "Later") : L("닫기", "Close")) { store.dismissOffer(binding.root) }.disabled(pulling)
            }
            if canPull {
                Text(L("소스만 받아요. 실행 중인 앱에 반영하려면 다시 빌드해야 해요.", "Updates the source only; rebuild to update the running app."))
                    .font(.system(size: 11)).foregroundColor(.secondary)
            }
        }.padding(10).background((canPull ? Color.accentColor : Color.orange).opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    // stable, main and the checked-out branch: name, what it is for, where it lives, version and last commit date.
    private func mainLine(_ line: GitBranchLine) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 10)).foregroundColor(.secondary).frame(width: 16)
            Text(line.branch).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            if let label = GitBranches.label(line.role) {
                Text(label).font(.system(size: 10, weight: .medium)).padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Self.tint(line.role).opacity(0.18), in: Capsule()).foregroundColor(Self.tint(line.role))
            }
            if line.current { Text(L("(현재)", "(current)")).font(.system(size: 11)).foregroundColor(.accentColor) }
            Text(GitBranches.purpose(line)).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
            Spacer(minLength: 6)
            Text(details(line)).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
        }
        .padding(.vertical, 2)
    }

    // Side branches of one kind on one line; the names open below it.
    private func groupLine(_ group: GitBranchGroup) -> some View {
        let key = binding.root + "\u{0}" + group.key, open = store.expanded.contains(key)
        return VStack(alignment: .leading, spacing: 2) {
            Button(action: { if open { store.expanded.remove(key) } else { store.expanded.insert(key) } }) {
                HStack(spacing: 6) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundColor(.secondary).frame(width: 16)
                    Text(GitBranches.purpose(group)).font(.system(size: 12)).foregroundColor(.primary)
                    Text(L("\(group.lines.count)개", "\(group.lines.count)")).font(.system(size: 11)).foregroundColor(.secondary)
                    Spacer(minLength: 6)
                    Text(([GitBranches.place(group)] + [group.latest.map { L("최근 ", "latest ") + Self.day($0) }].compactMap { $0 }).joined(separator: " · "))
                        .font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plainHit)
            if open {
                ForEach(group.lines) { line in
                    HStack(spacing: 6) {
                        Text(line.branch).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        if let tree = line.worktree { Text(L("(워크트리에서 사용 중)", "(in a worktree)")).font(.system(size: 11)).foregroundColor(.secondary).help(tree) }
                        Spacer(minLength: 6)
                        Text(details(line)).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
                    }
                    .padding(.leading, 22).textSelection(.enabled)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func details(_ line: GitBranchLine) -> String {
        ([GitBranches.sync(line) ?? GitBranches.place(line.place), line.version, line.date.map(Self.day)].compactMap { $0 }).joined(separator: " · ")
    }

    static func tint(_ role: GitBranchRow.Role) -> Color { role == .deploy ? .green : role == .beta ? .blue : .orange }
    static func day(_ date: Date) -> String {
        let f = DateFormatter(); f.locale = AppLanguage.current.locale; f.dateStyle = .medium; f.timeStyle = .short
        return f.string(from: date)
    }
    static func checked(_ date: Date?) -> String {
        guard let date else { return L("가져온 적 없음", "Never fetched") }
        return L("마지막 확인 ", "Last checked ") + day(date)
    }
}

// MARK: Paper status (paper plan ⑦)

// A paper project's state on its info tab: the stage and next steps from PAPER.md, the app's paper_check, each claim with
// its evidence, the figures, and the [해석] sentences waiting in the inbox. Read off the main thread (paper_check runs);
// kept per folder until Check again or the tab opens again.
final class PaperStatusStore: ObservableObject {
    static let shared = PaperStatusStore()
    @Published var statuses: [String: PaperProject.Status] = [:]
    @Published var loading: Set<String> = []
    func load(_ root: String) {
        guard !loading.contains(root) else { return }
        loading.insert(root)
        DispatchQueue.global(qos: .userInitiated).async {
            let status = PaperProject.status(root)
            DispatchQueue.main.async { self.statuses[root] = status; self.loading.remove(root) }
        }
    }
}

struct PaperStatusSection: View {
    let root: String
    @ObservedObject private var store = PaperStatusStore.shared

    var body: some View {
        let status = store.statuses[root], loading = store.loading.contains(root)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(L("논문 상태", "Paper status"), systemImage: "doc.text.magnifyingglass").font(.system(size: 15, weight: .semibold))
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button(L("다시 검사", "Check again")) { store.load(root) }.controlSize(.small).disabled(loading)
                    .help(L("PAPER.md를 다시 읽고 paper_check를 돌려요 (오프라인)", "Reads PAPER.md again and runs paper_check (offline)"))
                Button(L("PAPER.md 열기", "Open PAPER.md")) { NSWorkspace.shared.open(URL(fileURLWithPath: root).appendingPathComponent("PAPER.md")) }.controlSize(.small)
            }
            if let status {
                if let stage = status.stage {
                    labeled(L("현재 단계", "Current stage")) { Text(stage).font(.system(size: 12)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                }
                if let check = status.check {
                    labeled("paper_check") {
                        Text(check.summary.replacingOccurrences(of: "paper_check: ", with: "")).font(.system(size: 12))
                            .foregroundColor(check.errors > 0 ? .orange : .primary)
                    }
                } else {
                    labeled("paper_check") { Text(L("실행하지 못했어요", "Could not run")).font(.system(size: 12)).foregroundColor(.secondary) }
                }
                if !status.pending.isEmpty {
                    labeled(L("승인 대기", "Waiting for you")) {
                        Text(L("[해석] 문장 \(status.pending.count)개 — 알림함에서 하나씩 승인하거나 거절해요", "\(status.pending.count) [해석] sentences — approve or reject them one by one in the inbox"))
                            .font(.system(size: 12))
                    }
                }
                if !status.next.isEmpty {
                    labeled(L("다음 할 일", "Next steps")) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(status.next.enumerated()), id: \.offset) { n, step in
                                Text("\(n + 1). " + step).font(.system(size: 12)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                if !status.claims.isEmpty { table(L("주장과 근거", "Claims and evidence"), status.claims, empty: L("근거 없음", "no evidence")) }
                if !status.figures.isEmpty { table(L("그림", "Figures"), status.figures, empty: "", prefix: "Fig. ") }
                if status.stage == nil && status.claims.isEmpty && status.next.isEmpty {
                    Text(L("PAPER.md에 현재 단계·주장·다음 할 일이 아직 없어요.", "PAPER.md has no stage, claims or next steps yet.")).font(.system(size: 12)).foregroundColor(.secondary)
                }
            } else if !loading {
                Text(L("읽지 못했어요. 다시 검사를 눌러 주세요.", "Could not read it. Press Check again.")).font(.system(size: 12)).foregroundColor(.secondary)
            }
        }
        .onAppear { if store.statuses[root] == nil { store.load(root) } }
    }

    private func labeled<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundColor(.secondary).frame(width: 90, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }

    // Claims (id, claim, evidence, status) or figures (number, what it shows, made by, data status): the status column
    // stands out; a row without evidence says so.
    private func table(_ title: String, _ rows: [PaperProject.Row], empty: String, prefix: String = "") -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundColor(.secondary)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(prefix + row.id).font(.system(size: 12, weight: .semibold)).frame(width: 44, alignment: .leading)
                        Text(row.text).font(.system(size: 12)).lineLimit(2).textSelection(.enabled)
                        Spacer(minLength: 4)
                        if !row.status.isEmpty {
                            Text(row.status).font(.system(size: 11)).foregroundColor(.accentColor).lineLimit(2).multilineTextAlignment(.trailing).frame(maxWidth: 220, alignment: .trailing)
                        }
                    }
                    let evidence = row.evidence.isEmpty ? empty : row.evidence
                    if !evidence.isEmpty {
                        Text(evidence).font(.system(size: 11)).foregroundColor(row.evidence.isEmpty ? .orange : .secondary).lineLimit(2)
                            .padding(.leading, 50).textSelection(.enabled)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}
