import Cocoa
import PDFKit
import AILocalization
import AIRuntime
import AIWorkspace
import AIProjects

extension Discussion {
    func restartRoomSessions(disconnect: Bool = false) {
        do {
            try SessionStore.reset(currentID)
            if disconnect { change(currentID, save: true) { $0.documents = nil; $0.workspace = nil } }
            sessionNote = L("다음 질문에서 자료와 대화로 새 세션을 시작합니다.", "Next question starts fresh sessions from current materials and chat.")
        } catch { attachmentError = error.localizedDescription }
    }

    func chooseMaterials(folder: Bool) {
        guard !running && !importingMaterials else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folder; panel.canChooseFiles = !folder
        panel.allowsMultipleSelection = !folder
        panel.message = L("경로와 파일 목록만 연결합니다. AI가 필요할 때 파일을 직접 읽습니다.", "Link paths and file names only. AIs open needed files on demand.")
        guard panel.runModal() == .OK else { return }
        do {
            let roots = try panel.urls.map { url -> WorkspaceRoot in
                let path = url.resolvingSymlinksInPath()
                let info = try path.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                guard info.isDirectory == true || info.isRegularFile == true else { throw MaterialReader.error("일반 파일이나 폴더를 선택하세요.") }
                return WorkspaceRoot(path: path.path, directory: info.isDirectory == true)
            }
            // One "Link folder": a top-level Git folder with a remote becomes project work (Git tools, push);
            // any other folder gets the same full access with the Undo backup. Both are full auto unless turned off.
            let found = folder && configuration.mode == 0 ? roots.first.flatMap { try? ProjectProcess.inspect($0.path) } : nil
            let project = found.flatMap { identifyHere($0) }
            if found != nil && project == nil { return }
            try SessionStore.reset(currentID)
            change(currentID, save: true) { conversation in
                var binding = WorkspaceBinding(roots: project.map { [WorkspaceRoot(path: $0.root, directory: true, writable: true)] } ?? roots)
                binding.project = project
                conversation.workspace = binding
            }
            sessionNote = folder
                ? (project != nil ? L("Git 프로젝트 연결됨 · 완전 자동 (stable 배포만 허용 카드)", "Git project linked · full auto (only stable publishing asks)")
                                  : L("폴더 연결됨 · 완전 자동 (답할 때마다 백업, Undo 가능)", "Folder linked · full auto (backed up before each answer, Undo available)"))
                : L("경로 연결됨 · 보기. 원문은 요청할 때만 읽습니다.", "Linked · View. Contents are read only on demand.")
            attachmentError = nil
        } catch { attachmentError = error.localizedDescription }
    }

    // One "Attach file": pictures go into the question (the AI sees them); other files are linked by path
    // (read only, opened on demand) next to any folder already linked to this chat.
    func chooseFiles() {
        guard !running && !importingMaterials else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false; panel.canChooseFiles = true; panel.allowsMultipleSelection = true
        panel.message = L("사진은 질문에 바로 붙이고, 다른 파일은 AI가 필요할 때 열어 봐요.", "Pictures go into the question; other files are opened by the AI when needed.")
        guard panel.runModal() == .OK else { return }
        attachFiles(panel.urls)
    }

    // Shared by Attach file, drag and drop and paste. A PDF is not a picture: rendering it as one kept
    // only its first page, so it is linked like any other file and the AI reads all of it.
    // While answering only pictures attach: linking a file resets the AI session mid-answer.
    func attachFiles(_ urls: [URL]) {
        guard !importingMaterials else { return }
        let isImage = { (url: URL) in (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType?.conforms(to: .image)) == true }
        for url in urls where isImage(url) { importImageFile(url) }
        let others = urls.filter { !isImage($0) }
        guard !others.isEmpty else { return }
        guard !running else {
            attachmentError = L("답하는 중에는 사진만 첨부할 수 있어요. 다른 파일은 답이 끝난 뒤 넣어 주세요.",
                                "Only pictures can be attached while answering. Add other files when the answer is done.")
            return
        }
        do {
            let roots = try others.map { url -> WorkspaceRoot in
                let path = url.resolvingSymlinksInPath()
                guard (try path.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { throw MaterialReader.error("일반 파일을 선택하세요.") }
                return WorkspaceRoot(path: path.path, directory: false)
            }
            try SessionStore.reset(currentID)
            change(currentID, save: true) { conversation in
                var binding = conversation.workspace ?? WorkspaceBinding(roots: [])
                for root in roots where !binding.roots.contains(where: { $0.path == root.path }) { binding.roots.append(root) }
                conversation.workspace = binding
            }
            sessionNote = L("파일 연결됨 · 필요할 때 AI가 열어 봐요.", "Files linked · the AI opens them when needed.")
            attachmentError = nil
        } catch { attachmentError = error.localizedDescription }
    }
}
