import Cocoa
import ImageIO
import UniformTypeIdentifiers
import AIAccounts
import AIChatRecords
import AILocalization
import AIRuntime
import AIWorkspace

extension Discussion {
    var hasImages: Bool { !pendingImages.isEmpty || current.turns.contains { !($0.images ?? []).isEmpty } || (current.documents ?? []).contains { ($0.units ?? []).contains { !$0.images.isEmpty } } }
    // While the chat answers a message can still be sent: it waits (Discussion.enqueue).
    var canSend: Bool { (running || answeringCount < Self.maxRunning) && !importingMaterials && current.meetingOf == nil && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingImages.isEmpty || !current.attachedReviews.isEmpty) }

    // Pictures may be added while the chat answers: the message waits in the queue (send) with them.
    func importImageFile(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 25 * 1024 * 1024 else { throw ImageStore.Failure.invalid }
            try addImage(Data(contentsOf: url), name: url.lastPathComponent)
        } catch { attachmentError = L("이미지를 열 수 없습니다. 25MB 이하의 사진을 선택하세요.", "Could not open image. Choose an image under 25 MB.") }
    }

    func addPastedImages(_ pasteboard: NSPasteboard) -> Bool {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            attachFiles(urls)   // pictures into the question, other files (PDFs…) linked whole
            return true
        }
        if let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) {
            do { try addImage(data, name: L("붙여넣은 이미지", "Pasted image")) }
            catch { attachmentError = L("이미지를 첨부할 수 없습니다.", "Could not attach image.") }
            return true
        }
        return false
    }

    // nil: over the limit (attachmentError says so), nothing added.
    @discardableResult func addImage(_ data: Data, name: String) throws -> ChatImage? {
        // The AIs get only this message's photos, or the latest few without any (Discussion.recentImages), so a chat can hold many.
        guard pendingImages.count < 4, current.turns.flatMap({ $0.images ?? [] }).count + pendingImages.count < 200 else {
            attachmentError = L("한 메시지에 4장, 한 대화에 200장까지 첨부할 수 있습니다.", "Attach up to 4 images per message and 200 per chat.")
            return nil
        }
        let item = try ImageStore.importImage(data, name: name, conversationID: currentID)
        pendingImages.append(item)
        attachmentError = nil
        // While answering configure() waits; flushQueue switches the leader when the queued message starts.
        selectImageLeader(room: currentID)
        return item
    }

    // Where the photo viewer may offer Send and Attach: where the message box works (not a meeting, agent or older
    // record, a blank room, another Mac's chat, the board, a Space or the assistant).
    var composerOpen: Bool {
        currentID != Self.legacyHistoryRoom && current.meetingOf == nil && current.openRoom == nil
            && viewingRemote == nil && !viewingBoard && !viewingAssistant && navigation.viewingSpace == nil
    }

    // The photo viewer's picture into the message box, which then takes the typing. Returns why not (the 4-picture
    // limit, an unreadable picture), so the viewer keeps its edits open; nil when added.
    func attachEdited(_ data: Data, name: String) -> String? {
        do {
            guard try addImage(data, name: name) != nil else { return attachmentError }
        } catch {
            attachmentError = L("이미지를 첨부할 수 없습니다.", "Could not attach image.")
            return attachmentError
        }
        navigation.focusRequest += 1
        return nil
    }

    // Attach, the viewer's words after what is already typed, then the message box's own send (which may queue it, or
    // leave both in the box with the reason when the chat cannot send now).
    func sendEdited(_ data: Data, name: String, instruction: String) -> String? {
        if let reason = attachEdited(data, name: name) { return reason }
        let words = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty { draft = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? words : draft + "\n" + words }
        send()
        return nil
    }

    // A picture still waiting in the message box, edited in the viewer: the edit takes its place and the old copy goes.
    func replacePendingImage(_ old: ChatImage, with data: Data, name: String) -> String? {
        guard let index = pendingImages.firstIndex(where: { $0.id == old.id }) else {
            return L("이 첨부는 이미 보냈거나 지웠어요.", "This attachment was already sent or removed.")
        }
        do {
            pendingImages[index] = try ImageStore.importImage(data, name: name, conversationID: old.conversationID)
        } catch {
            attachmentError = L("이미지를 첨부할 수 없습니다.", "Could not attach image.")
            return attachmentError
        }
        try? ImageStore.remove(old)
        attachmentError = nil
        navigation.focusRequest += 1
        return nil
    }

    // File-based image input needs an inline leader. Keep the existing Claude-first fallback.
    func selectImageLeader(room: UUID) {
        guard configuration(of: room).leader.traits.pictures == .files else { return }
        let inline = Account.Provider.allCases.filter { $0.traits.kind == .cloud && $0.traits.pictures == .inline }
        configure(room: room) { config in config.leader = inline.first { config.participants.contains($0) } ?? inline.last! }
    }

    func removePendingImage(_ item: ChatImage) {
        do { try ImageStore.remove(item); pendingImages.removeAll { $0.id == item.id } }
        catch { attachmentError = L("첨부 파일을 지우지 못했습니다.", "Could not remove attachment.") }
    }

    public func discardPendingImages() {
        for item in pendingImages { try? ImageStore.remove(item) }
        pendingImages = []
        attachmentError = nil
        draft = ""
    }

    // fresh: a shorter prompt (summary + recent turns) for an AI that starts without a session it can resume.
    // `turn`: the answer's values, read when the call is made (pictures under their lock, models the answer's).
    func requestDebate(_ turn: TurnContext, _ account: Account, _ prompt: String, _ timeout: TimeInterval, _ token: DebateCancellation, hard: Bool = false, web: Bool = false,
                       fresh: String? = nil, workspace: WorkspaceBinding? = nil, screen: ChatApp.ScreenAnswer? = nil, steering: SteerChannel? = nil,
                       progress: ((AnswerProgress) -> Void)? = nil) -> Result<String, ModelFailure> {
        // `workspace` replaces the chat's folders for this one request (a read-only view for a second AI).
        let workspace = workspace ?? turn.workspace
        guard permits(account, room: turn.sessionRoom ?? currentID) else { return .failure(Enterprise.blocked(account)) }
        let picks = chatPicks(account, room: turn.sessionRoom ?? currentID)
        let progress = Discussion.notingEffort(progress, account, hard: hard, picks: picks)
        let selected: [MaterialContext.Part] = []
        let materialText = selected.isEmpty ? "" : "\n[Selected source excerpts; not an exhaustive review. Use Collaboration for full coverage.]\n" + MaterialContext.quote(selected)
        turn.pictures.lock.lock(); let shared = turn.pictures.images, sharedContext = turn.pictures.context; turn.pictures.lock.unlock()
        let pictures = shared + selected.flatMap(\.images)
        func wrap(_ text: String) -> String { materialText + (turn.documentText.isEmpty ? "" : turn.documentText + "\n") + text + (sharedContext.isEmpty ? "" : "\n" + sharedContext) }
        let full = wrap(prompt)
        let start = fresh.map(wrap) ?? full
        func conditions() -> RunConditions {
            let room = turn.sessionRoom ?? currentID
            let invocation = workspace.map { WorkspaceInvocation(binding: $0, room: room) }
            return Discussion.steered(.app(account, invocation, screen: screen), steering).thinkingHard(hard).picking(model: picks.model, effort: picks.effort, room: room.uuidString)
        }
        // What the call carries, the same with a session or without (what a fake answers by; until 2026-12-28 a session
        // call was always .chat, which no fake takes, so tests with a session reached the real CLI): the folders, else
        // Mac control's screen tools (.chat: no fake bypasses them), else pictures, else nothing (a plain answer).
        // Without folders the conditions are built here to know whether screen tools came (they start Mac control).
        let early = workspace == nil && screen != nil ? conditions() : nil
        let kind: ChatCall.Kind = workspace.map { .workspace($0) }
            ?? (early?.screenTools != nil ? .chat : pictures.isEmpty ? .plain : .pictures)
        let run: () -> RunConditions = { early ?? conditions() }
        // Only dedicated Claude / ChatGPT accounts keep sessions; others (Gemini) take the normal path.
        if let room = turn.sessionRoom, ModelHub.sessions(account) != nil {
            let sessions = ChatCall.Sessions(room: room, speaker: label(account), fresh: fresh.map(wrap),
                                             note: { text in DispatchQueue.main.async { self.sessionNote = text } })
            return turn.models.ask(account, ChatCall(kind: kind, prompt: full, images: pictures, timeout: timeout, web: web, run: run, sessions: sessions),
                                   cancel: token, progress: progress)
        }
        // Without folders too the chat's conditions go along: the stream and model name (progress), steering, and the
        // room a model on this Mac stays pinned to (until 2026-12-28 this path dropped them).
        return turn.models.ask(account, ChatCall(kind: kind, prompt: start, images: pictures, timeout: timeout, web: web, run: run),
                               cancel: token, progress: progress)
    }
}

// The model one answer ran on (AnswerProgress.model, only when the CLI's output named it), kept for the saved reply.
// Called on the answer's background thread; read after the answer returns.
final class AnswerModel {
    private let lock = NSLock()
    private var seen: String?
    private var ranIn: [String] = []
    private var speed: AnswerStats?
    var name: String? { lock.lock(); defer { lock.unlock() }; return seen }
    // A model on this Mac: how fast the reply came (the last call's, after any file reads).
    var stats: AnswerStats? { lock.lock(); defer { lock.unlock() }; return speed }
    // The Codex threads / agy conversations the answer ran in: its image tool's pictures are only looked for there.
    var sessions: [String] { lock.lock(); defer { lock.unlock() }; return ranIn }
    func note(_ update: AnswerProgress) {
        lock.lock(); defer { lock.unlock() }
        if case .model(let name) = update { seen = name }
        if case .session(let id) = update, !ranIn.contains(id) { ranIn.append(id) }
        if case .stats(let value) = update { speed = value }
    }
    // A progress that notes the model and passes everything on to `progress`.
    func watch(_ progress: ((AnswerProgress) -> Void)? = nil) -> (AnswerProgress) -> Void { { self.note($0); progress?($0) } }
}

/// Pictures from a drop (same as AI Face's PictureDrop). Finder hands over file URLs; the Photos app and
/// screenshot thumbnails hand over promised files (written when dropped, after an iCloud download if
/// needed) or only image data. Those are copied into a temporary folder first: `done(urls, folder)` runs on
/// the main thread, and the caller removes `folder` once it has read the files.
public enum PictureDrop {
    // Promised files (the Photos app, screenshot thumbnails) are on the drag pasteboard, not in the item types.
    public static func hasPromises(_ pasteboard: NSPasteboard = NSPasteboard(name: .drag)) -> Bool {
        pasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil)
    }

    public static func receive(_ providers: [NSItemProvider], pasteboard: NSPasteboard = NSPasteboard(name: .drag),
                        done: @escaping ([URL], URL?) -> Void) {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty { done(files, nil); return }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AI Illuminati drop " + UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var found: [URL] = []
        let lock = NSLock()
        let group = DispatchGroup()
        func keep(_ url: URL) { lock.lock(); found.append(url); lock.unlock() }

        let promises = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] ?? []
        if !promises.isEmpty {
            let queue = OperationQueue()
            for promise in promises {
                var waiting = max(1, promise.fileTypes.count)   // the reader runs once per promised file
                for _ in 0..<waiting { group.enter() }
                promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { url, error in
                    if error == nil { keep(url) }
                    lock.lock(); let leave = waiting > 0; waiting -= 1; lock.unlock()
                    if leave { group.leave() }
                }
            }
        } else {
            for provider in providers {
                guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else { continue }
                group.enter()
                provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                    defer { group.leave() }
                    guard let url else { return }   // removed when this returns: copy it now
                    let ext = UTType(type)?.preferredFilenameExtension ?? url.pathExtension
                    let name = (provider.suggestedName ?? url.deletingPathExtension().lastPathComponent) + "." + ext
                    let copy = folder.appendingPathComponent(String(UUID().uuidString.prefix(8)) + " " + name)
                    if (try? FileManager.default.copyItem(at: url, to: copy)) != nil { keep(copy) }
                }
            }
        }
        // Give up on anything that has not arrived after a minute (a stuck iCloud download).
        var finished = false
        let finish = {
            if finished { return }
            finished = true
            lock.lock(); let urls = found; lock.unlock()
            done(urls, folder)
        }
        group.notify(queue: .main, execute: finish)
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: finish)
    }
}

extension Discussion {
    func setWorkspaceLevel(_ level: WorkspaceLevel) {
        guard !running, WorkspaceLevel.offered.contains(level) else { return }
        do {
            try SessionStore.reset(currentID)
            change(currentID, save: true) { $0.workspace?.level = level }
        } catch { attachmentError = error.localizedDescription }
    }
}

extension Discussion {
    func undoWorkspace(_ turn: ChatTurn) {
        guard !running, !importingMaterials, turn.projectCommitted != true, turn.projectPushed != true, let path = turn.backupPath else { return }
        let room = currentID
        runningRooms.insert(room)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                var backup = try WorkspaceBackup.load(path)
                try backup.restore()
                DispatchQueue.main.async {
                    self.change(room, save: true) { conversation in
                        if let i = conversation.turns.firstIndex(where: { $0.id == turn.id }) { conversation.turns[i].undone = true }
                    }
                    self.runningRooms.remove(room)
                    self.sessionNote = L("백업 시점으로 복구하고 해시 일치를 확인했습니다.", "Restored the backup; original hashes match.")
                }
            } catch { DispatchQueue.main.async { self.runningRooms.remove(room); self.attachmentError = error.localizedDescription } }
        }
    }

    // The turn menu's "Restore files to before this turn…": the user's click and confirmation only (no AI tool calls
    // restoreFiles). Lists what the answer changed, then puts those files back from its start checkpoint after a fresh backup.
    func restoreFilesBeforeTurn(_ turn: ChatTurn) {
        guard !running, !importingMaterials, let path = turn.backupPath, let runID = UUID(uuidString: URL(fileURLWithPath: path).lastPathComponent) else { return }
        let room = currentID
        DispatchQueue.global(qos: .userInitiated).async {
            let files = WorkspaceBackup.restorePreview(runID: runID)
            DispatchQueue.main.async {
                guard !files.isEmpty else {
                    self.sessionNote = L("이 답의 Git 체크포인트에 되돌릴 파일이 없어요.", "This answer's Git checkpoint has no files to restore.")
                    return
                }
                let alert = NSAlert()
                alert.messageText = L("이 답 이전 상태로 파일 \(files.count)개를 되돌릴까요?", "Restore \(files.count) files to before this turn?")
                let shown = files.prefix(20).map { "• " + $0.kind + " · " + $0.path }.joined(separator: "\n") + (files.count > 20 ? "\n…" : "")
                alert.informativeText = shown + L("\n\n지금 상태를 먼저 백업해요. Git HEAD와 스테이징(index)은 그대로예요.",
                                                  "\n\nThe current state is backed up first. Git HEAD and the staging area (index) stay as they are.")
                alert.addButton(withTitle: L("되돌리기", "Restore"))
                alert.addButton(withTitle: L("취소", "Cancel"))
                guard alert.runModal() == .alertFirstButtonReturn, !self.running, !self.importingMaterials, self.currentID == room else { return }
                self.runningRooms.insert(room)
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try WorkspaceBackup.restoreFiles(runID: runID, paths: files.map(\.path))
                        DispatchQueue.main.async {
                            self.runningRooms.remove(room)
                            self.sessionNote = L("파일 \(files.count)개를 이 답 이전 상태로 되돌렸어요 (되돌리기 전 상태는 백업됨).", "Restored \(files.count) files to before this turn (the state before is backed up).")
                        }
                    } catch { DispatchQueue.main.async { self.runningRooms.remove(room); self.attachmentError = error.localizedDescription } }
                }
            }
        }
    }
}
