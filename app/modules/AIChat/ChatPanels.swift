import Cocoa
import SwiftUI
import UniformTypeIdentifiers
import ImageIO
import AIAccounts
import AIChatRecords
import AILocalization
import AIRuntime

// A chat from another Mac, read only: its turns as usual, and in place of the message box when it was
// written and checked, and "Continue on this Mac".
struct RemoteChatView: View {
    let viewing: RemoteViewing
    @ObservedObject var discussion: Discussion   // unfolded AI replies live in discussion.navigation.openEntries
    @ObservedObject var sync: DeviceSync

    var body: some View {
        VStack(spacing: 0) {
            if let snap = viewing.snapshot {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 28) {
                        ForEach(snap.turns) { turn in
                            TurnView(turn: turn, discussion: discussion, busy: true,
                                     openEntries: discussion.navigation.openEntries.intersection((turn.entries + (turn.peerNotes ?? [])).map(\.id)), accountLabels: [:],
                                     chatFolder: "", language: AppLanguage.current,
                                     askedTime: turn.askedAt.map { ChatTime.stamp($0) }, answeredTime: turn.answeredAt.map { ChatTime.stamp($0) })
                        }
                    }
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(.horizontal, 28).padding(.vertical, 20)
                    .frame(maxWidth: .infinity)
                }
            } else if viewing.loading {
                VStack { Spacer(); ProgressView().controlSize(.small); Spacer() }.frame(maxWidth: .infinity)
            } else {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: viewing.chat.status == .downloading ? "icloud.and.arrow.down" : "exclamationmark.triangle")
                        .font(.system(size: 28)).foregroundColor(.secondary)
                    Text(message).foregroundColor(.secondary).multilineTextAlignment(.center)
                    Spacer()
                }
                .padding(32).frame(maxWidth: .infinity)
            }
            bar
                .frame(maxWidth: 760)
                .padding(.horizontal, 28).padding(.top, 4).padding(.bottom, 18)
                .frame(maxWidth: .infinity)
        }
        // A newer copy arrived while it is open: show it.
        .onChange(of: sync.devices) { devices in
            guard let fresh = devices.first(where: { $0.id == viewing.chat.device })?.chats.first(where: { $0.chat == viewing.chat.chat }),
                  fresh != viewing.chat else { return }
            discussion.openRemote(fresh)
        }
    }

    private var message: String {
        switch viewing.chat.status {
        case .downloading: return L("iCloud에서 받는 중이에요. 잠시 뒤 다시 눌러 주세요.", "Downloading from iCloud. Click it again in a moment.")
        case .newerVersion: return L("이 대화는 더 새 버전의 앱이 저장했어요. 이 Mac의 앱을 업데이트하면 볼 수 있어요.", "A newer version of the app saved this chat. Update the app on this Mac to read it.")
        default: return L("이 대화를 읽을 수 없어요. 아직 동기화 중이거나 파일이 손상됐어요.", "This chat cannot be read. It may still be syncing, or the file is damaged.")
        }
    }

    private var bar: some View {
        let continued = discussion.continued(from: viewing.chat)
        return HStack(spacing: 10) {
            Image(systemName: "lock").foregroundColor(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(status).font(.system(size: 12)).foregroundColor(.secondary).lineLimit(2)
                if let snap = viewing.snapshot, snap.pictures > 0 {
                    Text(L("그림 \(snap.pictures)개는 \(viewing.chat.deviceName)에만 있어요.", "\(snap.pictures) pictures stay on \(viewing.chat.deviceName)."))
                        .font(.system(size: 11)).foregroundColor(.secondary)
                }
                if let earlier = continued.first {
                    Button(L("이 Mac에서 이어간 대화 열기: ", "Open the chat continued here: ") + earlier.title) { discussion.open(earlier.id) }
                        .buttonStyle(.link).font(.system(size: 11)).lineLimit(1)
                }
            }
            Spacer()
            Button(L("이 Mac에서 이어서 하기", "Continue on this Mac")) { discussion.continueRemote(viewing) }
                .buttonStyle(.borderedProminent)
                .disabled(viewing.snapshot == nil || discussion.importingMaterials)
                .help(L("이 Mac에 새 대화를 만들고 지금까지의 내용을 복사해요. 원래 기기의 대화는 그대로예요.",
                        "Makes a new chat on this Mac with everything so far. The chat on the other Mac stays as it is."))
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.10)))
    }

    private var status: String {
        var parts = [viewing.chat.deviceName]
        if let changed = viewing.snapshot?.updatedAt ?? viewing.chat.updatedAt { parts.append(L("내용 ", "changed ") + DeviceSync.ago(changed)) }
        if let checked = sync.lastChecked { parts.append(L("확인 ", "checked ") + DeviceSync.ago(checked)) }
        parts.append(L("읽기 전용", "read only"))
        return parts.joined(separator: " · ")
    }
}

struct AnswersPanel: View {
    @ObservedObject var discussion: Discussion
    let target: PanelAnswer
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let turn = target.turn
        let firstLine = turn.question.prefix { !$0.isNewline }
        let highlight = discussion.findHighlight(turn: turn.id, speaker: target.selected.name)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(L("답변", "Answers")).font(.system(size: 13, weight: .semibold))
                WindowDragRegion().frame(maxWidth: .infinity, maxHeight: .infinity)
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 11)).frame(width: 22, height: 22) }
                    .buttonStyle(.plainHit).foregroundColor(.secondary)
                    .help(L("답변 닫기", "Close answers"))
            }
            .padding(.horizontal, 14).frame(height: 40)
            tabs
            Divider()
            Text(L("질문: \(firstLine)", "Question: \(firstLine)"))
                .font(.system(size: 12)).foregroundColor(.secondary).lineLimit(1).truncationMode(.tail)
                .padding(.horizontal, 14).padding(.vertical, 10)
            ScrollViewReader { proxy in
                ScrollView {
                    AnswerColumnView(turn: turn, column: target.selected, highlight: highlight, answeredTime: target.answeredTime,
                                     reload: discussion.pictureReload(turn.id), allowsColorMenu: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.bottom, 12)
                }
                .onAppear { scrollToMatch(proxy) }
                .onChange(of: discussion.navigation.jumpCount) { _ in scrollToMatch(proxy) }
            }
            .id(target.selected.id)
            .focusable()
            .focused($focused)
            .simultaneousGesture(TapGesture().onEnded { focused = true })
        }
        .id(turn.id)
        .frame(width: ChatViewSize.panelWidth)
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.035))
        .onExitCommand(perform: close)
    }

    // Wait for the new tab to lay out and read the current query after the jump.
    private func scrollToMatch(_ proxy: ScrollViewProxy) {
        let jump = discussion.navigation.jumpCount
        DispatchQueue.main.async {
            guard discussion.navigation.jumpCount == jump, discussion.navigation.answersPanel?.turnID == target.turn.id,
                  discussion.navigation.answersPanel?.speaker == target.selected.name,
                  discussion.findHighlight(turn: target.turn.id, speaker: target.selected.name).current,
                  !target.selected.failed, let text = target.selected.text,
                  let match = ChatFind.firstBlock(text, discussion.navigation.findText) else { return }
            proxy.scrollTo(ChatMarkdown.BlockID(offset: match.index), anchor: UnitPoint(x: 0, y: match.fraction))
        }
    }

    private var tabs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(target.columns) { column in
                        let selected = column.id == target.selected.id
                        Button(action: { discussion.navigation.answersPanel = .init(turnID: target.turn.id, speaker: column.name) }) {
                            HStack(spacing: 5) {
                                Circle().fill(Account.Provider.of(speaker: column.name)?.color ?? .secondary).frame(width: 7, height: 7)
                                Text(column.name).font(.system(size: 12, weight: selected ? .semibold : .regular))
                            }
                            .padding(.vertical, 7).contentShape(Rectangle())
                            .overlay(alignment: .bottom) { if selected { Color.accentColor.frame(height: 2) } }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 14)
            }
            .onAppear { proxy.scrollTo(target.selected.id) }
            .onChange(of: target.selected.id) { proxy.scrollTo($0) }
        }
    }
}

// The chat's notes on the right: only the user edits them; each answer reads them (see ChatNotes).
struct NotesPanel: View {
    let room: UUID
    let close: () -> Void
    @ObservedObject var notes = ChatNotes.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(L("메모", "Notes")).font(.system(size: 13, weight: .medium))
                WindowDragRegion().frame(maxWidth: .infinity, maxHeight: .infinity)
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 11)).frame(width: 22, height: 22) }
                    .buttonStyle(.plainHit).foregroundColor(.secondary)
                    .help(L("메모 접기", "Hide notes"))
            }
            .padding(.horizontal, 14).frame(height: 40)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $notes.text)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .accessibilityLabel(L("이 대화의 메모", "Notes for this chat"))
                if notes.text.isEmpty {
                    Text(L("이 대화의 메모예요. 나만 고칠 수 있고, AI는 답할 때 읽기만 해요.",
                           "Notes for this chat. Only you edit them; the AI reads them when it answers."))
                        .font(.system(size: 13)).foregroundColor(.secondary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 10).padding(.bottom, 10)
            Text(L("AI는 읽기만 해요", "The AI only reads these"))
                .font(.system(size: 11)).foregroundColor(.secondary)
                .padding(.horizontal, 14).padding(.bottom, 12)
        }
        .frame(width: ChatViewSize.panelWidth)
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.035))
        .onAppear { notes.open(room) }
        .onChange(of: room) { notes.open($0) }
        .onDisappear { notes.flush() }
    }
}

// Pictures an AI made: a row of thumbnails, each opening large over the chat (PhotoOverlay).
private struct PictureStrip: View {
    let images: [ChatImage]
    let size: CGFloat
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(images) { item in
                    Button(action: { PhotoViewer.shared.show(item) }) {
                        AttachmentThumbnail(item: item, size: size)
                    }
                    .buttonStyle(.plainHit)
                    .help(item.made.map { item.name + "\n" + $0.line } ?? item.name)
                    .contextMenu { PhotoViewer.menu(item) }
                    .accessibilityLabel(L("그림 열기: ", "Open picture: ") + item.name)
                }
            }
        }
    }
}

// A picture where its marker was in the reply: as wide as the chat allows, at most `maxSide` points
// and never larger than the picture itself.
struct InlinePicture: View {
    let item: ChatImage
    let maxSide: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            picture
            if let made = item.made { PictureMadeLine(made: made) }
        }
    }
    private var picture: some View {
        Button(action: { PhotoViewer.shared.show(item) }) {
            if let image = AttachmentThumbnail.thumbnail(item.url, size: maxSide) {
                // The copy is twice maxSide in pixels, so half its pixels is the picture's own size, capped at maxSide.
                let w = image.size.width / 2, h = image.size.height / 2
                let fit = min(1, maxSide / max(w, h, 1))
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: max(1, w * fit))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Image(systemName: "photo").foregroundColor(.secondary)
                    .frame(width: 120, height: 90).background(Color.secondary.opacity(0.1)).clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .buttonStyle(.plainHit)
        .help(item.name)
        .contextMenu { PhotoViewer.menu(item) }
        .accessibilityLabel(L("그림 열기: ", "Open picture: ") + item.name)
    }
}

// Under a picture drawn on this Mac: "1024×576 · 8 step · seed 42 · 41초" and Copy, which gives the "/draw …" text that
// draws the same picture again (pasted into the message box as is).
private final class CopiedFlag: ObservableObject { @Published var on = false }
struct PictureMadeLine: View {
    let made: PictureMade
    @StateObject private var copied = CopiedFlag()
    var body: some View {
        HStack(spacing: 6) {
            Text(made.line).font(.system(size: 11).monospacedDigit()).foregroundColor(.secondary).textSelection(.enabled)
            Button(action: {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(made.command, forType: .string)
                copied.on = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [copied] in copied.on = false }
            }) {
                Label(copied.on ? L("복사됨", "Copied") : L("복사", "Copy"), systemImage: copied.on ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11)).frame(minHeight: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plainHit).foregroundColor(.accentColor)
            .help(L("같은 그림을 다시 그리는 글을 복사해요: ", "Copies the text that draws this picture again: ") + made.command)
        }
    }
}

// Under a reply: one line "그림 3개 · 모두 저장"; opened, a small list with a save button for each picture.
// Pictures the text has no place for (no marker line) keep their preview row here.
private final class PictureListFold: ObservableObject { @Published var expanded = false }
struct PictureList: View {
    let images: [ChatImage]
    let text: String
    let size: CGFloat
    @StateObject private var fold = PictureListFold()

    var body: some View {
        let placed = ChatMarkdown.placedPictures(text)
        let loose = images.filter { !placed.contains($0.name) }
        VStack(alignment: .leading, spacing: 6) {
            if !loose.isEmpty { PictureStrip(images: loose, size: size) }
            HStack(spacing: 6) {
                Button(action: { fold.expanded.toggle() }) {
                    HStack(spacing: 4) {
                        Image(systemName: "photo.on.rectangle")
                        Text(images.count == 1 ? L("그림 1개", "1 picture") : L("그림 \(images.count)개", "\(images.count) pictures"))
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(fold.expanded ? 90 : 0))
                    }
                    .frame(minHeight: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plainHit)
                .help(fold.expanded ? L("목록 접기", "Hide the list") : L("그림 목록 보기", "Show the pictures"))
                Text("·")
                Button(L("모두 저장", "Save all")) { PhotoViewer.saveAll(images) }
                    .buttonStyle(.link)
                    .help(L("그림을 모두 한 폴더에 저장해요", "Saves every picture into one folder"))
            }
            .font(.system(size: 12)).foregroundColor(.secondary)
            if fold.expanded {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(images) { item in
                        HStack(spacing: 8) {
                            Button(action: { PhotoViewer.shared.show(item) }) { AttachmentThumbnail(item: item, size: 32) }
                                .buttonStyle(.plainHit)
                                .help(L("크게 보기", "View large"))
                            Text(item.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                            Button(action: { PhotoViewer.save(item) }) {
                                Image(systemName: "square.and.arrow.down").font(.system(size: 12)).frame(width: 22, height: 22)
                            }
                            .buttonStyle(.plainHit).foregroundColor(.secondary)
                            .help(L("저장…", "Save…"))
                            .accessibilityLabel(L("저장: ", "Save: ") + item.name)
                        }
                        .contextMenu { PhotoViewer.menu(item) }
                    }
                }
                .padding(.leading, 4)
            }
        }
    }
}

// The photo clicked in the chat, shown large over the window (no @State, see ChatLayout in ChatWindow.swift). Clicking it again closes it.
final class PhotoViewer: ObservableObject {
    static let shared = PhotoViewer()
    // Another picture, or none (closed, another chat): its edits start over.
    @Published var image: ChatImage? { didSet { if image?.id != oldValue?.id { editor.open(image) } } }
    let editor = PhotoEditor()
    // The chat a picture belongs to, for its saved file name (set by the chat window).
    var chatTitle: (UUID) -> String? = { _ in nil }

    func show(_ item: ChatImage) { image = image?.id == item.id ? nil : item }

    // Preview, Finder and Save stay one right-click away.
    // The viewer passes its own Save, which saves the edit.
    @ViewBuilder static func menu(_ item: ChatImage, save: (() -> Void)? = nil) -> some View {
        Button(L("미리보기에서 열기", "Open in Preview")) { NSWorkspace.shared.open(item.url) }
        Button(L("Finder에서 보기", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        Button(L("저장…", "Save…")) { if let save { save() } else { Self.save(item) } }
    }

    private static func fileName(_ item: ChatImage, name: String? = nil) -> String {
        Pictures.saveName(chat: shared.chatTitle(item.conversationID), picture: name ?? item.name)
    }

    // One picture, where the user picks (the panel asks before replacing a file). `edited`: the viewer's edit (PNG and
    // its name) written instead of the picture's file, which is never written to.
    static func save(_ item: ChatImage, edited: (data: Data, name: String)? = nil) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName(item, name: edited?.name)
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url,
              url.standardizedFileURL.resolvingSymlinksInPath() != item.url.standardizedFileURL.resolvingSymlinksInPath() else { return }
        // Copied next to the target first, then swapped in: a failed copy leaves the old file as it was.
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).png")
        do {
            if let edited { try edited.data.write(to: temporary) } else { try FileManager.default.copyItem(at: item.url, to: temporary) }
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            failed(error)
        }
    }

    // Every picture into one folder; a name already there gets a number ("… 2.png"), nothing is replaced.
    static func saveAll(_ items: [ChatImage]) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("저장", "Save")
        panel.message = L("그림 \(items.count)개를 저장할 폴더를 골라 주세요.", "Choose a folder for the \(items.count) pictures.")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        var saved: [URL] = []
        for item in items {
            let name = Pictures.freeName(fileName(item)) { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
            let url = folder.appendingPathComponent(name)
            do { try FileManager.default.copyItem(at: item.url, to: url); saved.append(url) } catch { failed(error); break }
        }
        if !saved.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(saved) }
    }

    private static func failed(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L("그림을 저장하지 못했어요", "Could not save the picture")
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
}

// One photo as large as the window allows, over a dimmed chat. A click beside it or Esc closes it; double-click opens it
// in Preview. A tool in the bar below marks it up or crops it (PhotoEditor.swift); then Send or Attach puts the edit into
// the chat (`actions`, nil where the message box is not usable) and Save saves it. Edits are never closed away unasked.
struct PhotoOverlay: View {
    let item: ChatImage
    @ObservedObject var editor: PhotoEditor
    let actions: PhotoActions?
    let close: () -> Void
    @FocusState private var instructionFocused: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.72).contentShape(Rectangle()).onTapGesture { if !editor.hasEdits { close() } }
            // Esc: the typing, then the tool, then closing (asking first when edited).
            Button("") { if !editor.escape() { requestClose() } }
                .keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    // Only over the chat area now, so no room for the traffic lights; the bar still moves the window.
                    WindowDragRegion().frame(maxWidth: .infinity, maxHeight: .infinity)
                    Text(item.name).font(.system(size: 13, weight: .medium)).foregroundColor(.white)
                        .lineLimit(1).truncationMode(.middle)
                    WindowDragRegion().frame(maxWidth: .infinity, maxHeight: .infinity)
                    Button(action: { NSWorkspace.shared.open(item.url) }) {
                        Image(systemName: "arrow.up.forward.square").font(.system(size: 14)).frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plainHit).foregroundColor(.white.opacity(0.85))
                    .help(L("미리보기에서 열기", "Open in Preview"))
                    Button(action: save) {
                        Image(systemName: "square.and.arrow.down").font(.system(size: 14)).frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plainHit).foregroundColor(.white.opacity(0.85))
                    .help(editor.state.isEdited ? L("편집한 그림 저장…", "Save the edited picture…") : L("저장…", "Save…"))
                    Button(action: requestClose) { Image(systemName: "xmark").font(.system(size: 13)).frame(width: 28, height: 28) }
                        .buttonStyle(.plainHit).foregroundColor(.white.opacity(0.85))
                        .help(L("사진 닫기 (Esc)", "Close photo (Esc)"))
                }
                .padding(.horizontal, 12).frame(height: 44)
                Group {
                    // Chat pictures are stored at most 1600 px on a side (ImageStore); PhotoEditor reads the file once.
                    if let picture = editor.picture {
                        PhotoMarkupCanvas(editor: editor, picture: picture) { NSWorkspace.shared.open(item.url) }
                            .contextMenu { PhotoViewer.menu(item, save: save) }
                            .accessibilityLabel(item.name)
                    } else {
                        Text(L("사진을 열 수 없어요", "Could not open the photo")).font(.callout).foregroundColor(.white.opacity(0.8))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 20).padding(.bottom, 12)
                if editor.picture != nil {
                    PhotoEditBar(editor: editor, shortcuts: !instructionFocused).padding(.bottom, 10)
                    if let actions, editor.tool != nil || editor.state.isEdited { actionRow(actions) }
                }
            }
            .padding(.bottom, 10)
        }
        .environment(\.colorScheme, .dark)
        .transition(.opacity)
    }

    // Send (with what to tell the AI) and Attach; for a picture still waiting in the message box, Attach alone.
    private func actionRow(_ actions: PhotoActions) -> some View {
        VStack(spacing: 6) {
            if let error = editor.error {
                Text(error).font(.system(size: 12)).foregroundColor(Color(red: 1, green: 0.45, blue: 0.4))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if let send = actions.send {
                    TextField(L("AI에게 할 말 (선택)", "Tell the AI (optional)"), text: $editor.instruction)
                        .textFieldStyle(.roundedBorder)
                        .focused($instructionFocused)
                        .onSubmit { finish { send($0, $1, editor.instruction) } }
                        .frame(maxWidth: 420)
                    Button(L("보내기", "Send")) { finish { send($0, $1, editor.instruction) } }
                        .buttonStyle(.borderedProminent)
                        .help(L("편집한 그림과 적은 말을 이 채팅으로 보내요", "Sends the edited picture and your words to this chat"))
                }
                Button(actions.replaces ? L("첨부 바꾸기", "Replace attachment") : L("채팅에 첨부", "Attach to chat")) { finish(actions.attach) }
                    .disabled(actions.replaces && !editor.hasEdits)
                    .help(actions.replaces ? L("메시지 상자의 이 첨부를 편집한 그림으로 바꿔요", "Puts the edited picture in place of this attachment in the message box")
                          : L("편집한 그림을 메시지 상자에 붙여요. 보내기 전에 더 적을 수 있어요", "Adds the edited picture to the message box, to send with more words"))
            }
        }
        .padding(.horizontal, 20)
    }

    private func finish(_ action: (Data, String) -> String?) { if editor.finish(action) { close() } }

    private func save() {
        guard editor.hasEdits else { PhotoViewer.save(item); return }
        guard let output = editor.output() else { editor.error = L("편집한 그림을 만들지 못했어요.", "Could not make the edited picture."); return }
        PhotoViewer.save(item, edited: output)
    }

    private func requestClose() {
        guard editor.hasEdits else { close(); return }
        let alert = NSAlert()
        alert.messageText = L("편집한 내용을 버릴까요?", "Discard your edits?")
        alert.informativeText = L("그린 표시와 자르기가 사라져요. 원본 그림은 그대로예요.", "Your marks and crop will be lost. The original picture stays as it was.")
        alert.addButton(withTitle: L("버리기", "Discard"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        if alert.runModal() == .alertFirstButtonReturn { close() }
    }
}

struct AttachmentThumbnail: View {
    let item: ChatImage
    let size: CGFloat
    var body: some View {
        Group {
            if let image = Self.thumbnail(item.url, size: size) {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "photo").foregroundColor(.secondary)
            }
        }
        .frame(width: size, height: size)
        .background(Color.secondary.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // A small copy (twice the shown size, for Retina), read once: redrawing the chat must not decode full pictures again.
    // Missing files are not remembered, so a picture still being written shows once it exists.
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 300
        return cache
    }()

    static func thumbnail(_ url: URL, size: CGFloat) -> NSImage? {
        let key = "\(Int(size))|\(url.path)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceShouldCacheImmediately: true,
                       kCGImageSourceThumbnailMaxPixelSize: Int(size * 2)] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let image = NSImage(cgImage: small, size: NSSize(width: small.width, height: small.height))
        cache.setObject(image, forKey: key)
        return image
    }
}

// Photos from Finder, the Photos app or a screenshot thumbnail (see PictureDrop).
struct ImageAttachmentDropDelegate: DropDelegate {
    let discussion: Discussion
    func validateDrop(info: DropInfo) -> Bool {
        // The board and Project info take their own drops; the chat behind them is not shown.
        !discussion.viewingBoard && (info.hasItemsConforming(to: [UTType.fileURL, UTType.image]) || PictureDrop.hasPromises())
    }
    func dropEntered(info: DropInfo) { discussion.navigation.imageDropActive = validateDrop(info: info) }
    func dropExited(info: DropInfo) { discussion.navigation.imageDropActive = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: validateDrop(info: info) ? .copy : .forbidden) }
    func performDrop(info: DropInfo) -> Bool {
        discussion.navigation.imageDropActive = false
        guard validateDrop(info: info) else { return false }
        let conversationID = discussion.currentID
        PictureDrop.receive(info.itemProviders(for: [UTType.image])) { urls, folder in
            defer { if let folder { try? FileManager.default.removeItem(at: folder) } }
            guard discussion.currentID == conversationID else { return }
            if urls.isEmpty { discussion.attachmentError = L("파일을 첨부할 수 없습니다.", "Could not attach file."); return }
            // Pictures attach, others (PDFs…) are linked whole. Promised files (Mail, …) sit in a temporary
            // folder removed below, so those are first copied into the chat's own folder.
            guard folder != nil else { discussion.attachFiles(urls); return }
            do { discussion.attachFiles(try RoomDocuments.keepDropped(urls, room: conversationID)) }
            catch { discussion.attachmentError = L("파일을 첨부할 수 없습니다.", "Could not attach file.") }
        }
        return true
    }
}

// One AI reply in the chat: name and a one-line summary, with the full text folded underneath.
struct EntryRow: View {
    let entry: ChatTurn.Entry
    @Binding var isOpen: Bool
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: { withAnimation(.easeInOut(duration: 0.15)) { isOpen.toggle() } }) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TurnView.named(Text(label)
                        .font(.caption.bold())
                        .foregroundColor(entry.failed ? .red : Account.Provider.of(speaker: entry.speaker)?.color ?? .secondary),
                                   model: entry.failed ? nil : entry.model)
                        .fixedSize()
                    Text(entry.failed ? entry.text : entry.shortLine)
                        .lineLimit(isOpen ? nil : 1)
                        .foregroundColor(entry.failed ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plainHit)
            .help(isOpen ? L("접기", "Collapse") : L("자세히 보기", "Show full reply"))
            .accessibilityLabel(label + ": " + entry.shortLine)
            .aiColorMenu(Account.Provider.of(speaker: entry.speaker))
            if let images = entry.images, !images.isEmpty {
                PictureStrip(images: images, size: 110)
            }
            if isOpen && !entry.failed {
                VStack(alignment: .leading, spacing: 6) {
                    if let focus = entry.focus {
                        Text(L("대표의 논점: ", "Moderator focus: ") + focus).font(.caption).foregroundColor(.secondary)
                    }
                    MarkdownText(text: entry.text).textSelection(.enabled)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor))
                .cornerRadius(8)
            }
        }
    }

}
