import Cocoa
import SwiftUI
import UniformTypeIdentifiers
import AIAccounts
import AIChatRecords
import AILocalization
import AIRuntime
import AIWorkspace
import AIProjects

// The message box under the chat (ChatView): the text, @ and / lists, the + menu, the waiting messages, the chips
// for who answers and how, the team settings and send. It observes what it reads itself, so a model, usage or memory
// change redraws the box, not the whole window. Focus requests live on Discussion and are read from there.
struct ChatComposer<Model: ChatSettings>: View {
    @ObservedObject var discussion: Discussion
    @ObservedObject var model: Model   // discussion.model: accounts, usage and local models the chips list

    @ObservedObject private var modelChoices = ChatModelChoices.shared
    @AppStorage(AIColors.revisionKey, store: .app) private var aiColorsRevision = 0   // an AI's color changed: redraw

    var body: some View { composer }

    // The message box: text on top, then + on the left and who answers and send on the right. A meeting's own chat
    // is read only: a bar back to the chat it was held for instead.
    @ViewBuilder private var composer: some View {
        if discussion.currentID == Discussion.legacyHistoryRoom {
            Text(L("이전 기록 · 읽기 전용", "Archived history · read only")).foregroundColor(.secondary).padding()
        } else if let link = discussion.current.meetingOf { meetingBar(link) } else { messageBox }
    }

    private func meetingBar(_ link: MeetingLink) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "person.3").foregroundColor(.secondary)
            Text(discussion.current.seatOf != nil ? L("방 \(discussion.conversation(discussion.current.seatOf!.room).openRoom?.tag() ?? "R0") 실행 과정 · 읽기 전용", "Room \(discussion.conversation(discussion.current.seatOf!.room).openRoom?.tag() ?? "R0") run steps · read only")
                 : discussion.current.coordinatorAgent != nil ? L("Coordinator의 에이전트 대화 · 읽기 전용", "Coordinator's agent chat · read only")
                 : discussion.current.agentOf != nil ? L("에이전트 기록 · 읽기 전용", "Agent record · read only")
                 : L("회의 기록 · 읽기 전용", "Meeting record · read only")).font(.system(size: 13)).foregroundColor(.secondary)
            Spacer()
            if let seat = discussion.current.seatOf, discussion.conversations.contains(where: { $0.id == seat.room }) {
                Button(L("← 방으로", "← Back to the room")) { discussion.open(seat.room) }.buttonStyle(.link).font(.system(size: 13))
            } else if discussion.conversations.contains(where: { $0.id == link.room }) {
                Button(L("← 원래 채팅으로", "← Back to the chat")) {
                    discussion.open(link.room); discussion.navigation.jumpTurn = link.turn; discussion.navigation.jumpCount += 1
                }
                .buttonStyle(.link).font(.system(size: 13))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.primary.opacity(0.10)))
    }

    private var messageBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = discussion.attachmentError {
                Text(error).font(.caption).foregroundColor(.red)
            }
            if discussion.hasImages && discussion.configuration.mode != 0 {
                Text(discussion.configuration.mode == 3
                     ? L("그림은 Claude·ChatGPT가 읽고, Gemini에는 근거 메모를 공유합니다.", "Claude/ChatGPT read images; Gemini receives their evidence notes.")
                     : L("사진과 AI가 그린 그림은 참여한 모든 AI에게 전달돼요(Gemini는 파일로 봐요).", "Photos and pictures the AIs drew go to every participating AI (Gemini reads them as files)."))
                    .font(.caption).foregroundColor(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                if !(discussion.current.queued ?? []).isEmpty || !(discussion.steering[discussion.currentID] ?? []).isEmpty { waitingList }
                if discussion.navigation.mentionQuery != nil { mentionList }
                if discussion.navigation.slashMenu != nil || discussion.navigation.drawSlash != nil { slashList }
                if let text = discussion.navigation.drawText, !discussion.navigation.drawClosed { DrawOptionsPanel(discussion: discussion, text: text) }
                if !discussion.current.attachedReviews.isEmpty {
                    ReviewChip(discussion: discussion).id(discussion.currentID)
                }
                if !discussion.pendingImages.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(discussion.pendingImages) { item in
                                ZStack(alignment: .topTrailing) {
                                    // Opens in the photo viewer, whose edit can replace it here (ChatView.photoActions).
                                    Button(action: { PhotoViewer.shared.show(item) }) { AttachmentThumbnail(item: item, size: 56) }
                                        .buttonStyle(.plainHit)
                                        .accessibilityLabel(L("첨부 열기: ", "Open attachment: ") + item.name)
                                    Button(action: { discussion.removePendingImage(item) }) {
                                        Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, .black.opacity(0.7))
                                    }
                                    .buttonStyle(.plainHit)
                                    .accessibilityLabel(L("첨부 제거: ", "Remove attachment: ") + item.name)
                                    .disabled(discussion.importingMaterials)
                                }
                                .help(item.name + "\n" + L("클릭하면 크게 보고 표시·자르기를 할 수 있어요", "Click to view large, mark up or crop"))
                            }
                        }
                    }
                }
                if let reply = discussion.draftReply {
                    let line = discussion.current.quote(reply)
                    QuoteBar(title: L("\(reply.name)에게 답장", "Reply to \(reply.name)"), text: line.text,
                             jump: line.turn == nil ? nil : { discussion.visit(line, from: nil) },
                             cancel: { discussion.draftReply = nil })
                }
                ZStack(alignment: .topLeading) {
                    if discussion.draft.isEmpty {
                        Text(discussion.configuration.mode == 0 ? L("무엇이든 물어보세요", "How can I help you today?") : L("메시지를 입력하세요…", "Write a message…"))
                            .font(.system(size: 14))
                            .foregroundColor(.secondary)
                            .padding(.leading, 5).padding(.top, 2)
                            .allowsHitTesting(false)
                    }
                    MultilineInput(text: $discussion.draft, height: Binding(get: { discussion.navigation.inputHeight }, set: { discussion.navigation.inputHeight = $0 }),
                                   onSend: { discussion.send() }, onPasteImages: { discussion.addPastedImages($0) },
                                   onKey: { event, editor in mentionKey(event, editor) },
                                   onTextChange: { editor in mentionChanged(editor) }, focusRequest: discussion.navigation.focusRequest)
                        .frame(height: discussion.navigation.inputHeight)
                        .accessibilityLabel(L("질문 입력", "Message"))
                }
                HStack(spacing: 10) {
                    plusMenu
                    if discussion.configuration.mode == 0 && discussion.current.meetingOf == nil {
                        // A Space (a small app) made from what is typed: the words say so, and the AI hears the Space rules.
                        Button(action: { discussion.askForSpace() }) {
                            Image(systemName: "square.grid.2x2").font(.system(size: 13)).frame(width: 28, height: 28)
                                .background(Circle().strokeBorder(Color.primary.opacity(0.15)))
                        }
                        .buttonStyle(.plainHit).foregroundColor(.secondary)
                        .disabled(discussion.running || discussion.importingMaterials)
                        .help(L("Space 만들기: 적은 내용으로 작은 앱(트래커·보드·게임)을 만들어요", "Make a Space: a small app (tracker, board, game) from what you type"))
                        .accessibilityLabel("Space")
                    }
                    if discussion.importingMaterials {
                        ProgressView().controlSize(.small)
                        Text(L("자료를 가져오는 중…", "Importing materials…")).font(.system(size: 12)).foregroundColor(.secondary)
                    }
                    if discussion.running {
                        Text(discussion.stopping ? L("중지 중…", "Stopping…") : L("답변 중…", "Responding…"))
                            .font(.system(size: 12)).foregroundColor(.secondary)
                    }
                    Spacer()
                    if !discussion.routeChoices.isEmpty && !discussion.running { routeChip }
                    if discussion.configuration.mode == 0 && !discussion.running { accountChip; modelChip; effortChip }
                    if discussion.configuration.mode != 0 && !discussion.running { teamChip }
                    composerAction
                }
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
            // A light wash over the box colour, so the box stands out from the page in dark mode too.
            .background(RoundedRectangle(cornerRadius: 20).fill(Color.primary.opacity(0.045)))
            .background(RoundedRectangle(cornerRadius: 20).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.primary.opacity(0.10)))
            .shadow(color: .black.opacity(0.07), radius: 10, y: 3)
        }
    }

    // Who takes part (the crown is the moderator) and, for discussions, turns and length; click for all settings.
    private var teamChip: some View {
        let config = discussion.configuration
        let accounts = discussion.model.accounts
        var names: [String]
        switch config.mode {
        case 3:
            names = accounts.filter { config.accountIDs?.contains($0.id) ?? false }
                .map { ($0.id == config.leaderAccountID ? "👑 " : "") + discussion.label($0) }
        case 4:
            names = accounts.filter { !(config.voteSkippedIDs ?? []).contains($0.id) && !ModelHub.pairEntry($0) }.map { discussion.label($0) }
        default:
            names = config.order.filter { config.participants.contains($0) }
                .map { ($0 == config.leader ? "👑 " : "") + $0.title }
        }
        if names.isEmpty { names = [L("참여 AI 고르기", "Choose participants")] }
        var summary = names.count > 3 ? names.prefix(2).joined(separator: " · ") + L(" 외 \(names.count - 2)", " +\(names.count - 2)") : names.joined(separator: " · ")
        if (1...2).contains(config.mode) {
            summary += "  " + L("\(config.turnsPerAI ?? 4)회", "\(config.turnsPerAI ?? 4) turns") + " · " + SpeechLength.name(SpeechLength.clamp(config.speechLength)).components(separatedBy: " · ").first!
        }
        return Button(action: { discussion.navigation.teamSettingsOpen.toggle() }) {
            HStack(spacing: 4) {
                Text(summary).foregroundColor(.primary)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundColor(.secondary)
            }
            .font(.system(size: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("참여 AI와 이 모드의 설정", "Participants and settings for this mode"))
        .popover(isPresented: Binding(get: { discussion.navigation.teamSettingsOpen }, set: { discussion.navigation.teamSettingsOpen = $0 }), arrowEdge: .bottom) { teamSettings }
        .disabled(discussion.importingMaterials)
    }

    // @ in plain chat: a numbered list of accounts above the text. 1–9 or Return picks, ↑↓ moves, Esc closes;
    // a picked name is one colored piece that ⌫ removes at once.
    private var mentionList: some View {
        let list = discussion.picks.mentionCandidates()
        return VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(list.enumerated()), id: \.element.id) { n, account in
                let usage = discussion.model.latestUsage[account.id]
                Button(action: { if let editor = discussion.navigation.mentionEditor { pickMention(account, editor) } }) {
                    HStack(spacing: 8) {
                        Text("\(n + 1)").font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .frame(width: 18, height: 18)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                        Circle().fill(account.provider.color).frame(width: 7, height: 7)
                        Text(discussion.label(account)).font(.system(size: 13))
                        Spacer()
                        Text(AutoPick.usageLine(usage))
                            .font(.system(size: 11)).foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 8).frame(height: 28)
                    .background(n == discussion.navigation.mentionIndex ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Text(L("숫자나 Enter로 고르기 · Esc 닫기", "Number or Return to pick · Esc to close"))
                .font(.system(size: 10)).foregroundColor(.secondary).padding(.horizontal, 8).padding(.top, 2)
        }
        .padding(4)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    // "/" at the start of a message: the ways this chat offers, narrowed as the word is typed. Return or Tab picks
    // (the word becomes "/work "), ↑↓ moves, Esc closes.
    private var slashList: some View {
        let list = discussion.navigation.slashMenu?.choices ?? []
        return VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(list.enumerated()), id: \.element) { n, choice in
                Button(action: { if let editor = discussion.navigation.mentionEditor { pickSlash(choice, editor) } }) {
                    HStack(spacing: 8) {
                        Image(systemName: choice.icon).font(.system(size: 11)).frame(width: 18, height: 18)
                        Text(choice.title).font(.system(size: 13))
                        Text(Route.words(choice).map { "/" + $0 }.joined(separator: "  "))
                            .font(.system(size: 11).monospaced()).foregroundColor(.secondary)
                        Spacer()
                        Text(Route.hint(choice)).font(.system(size: 11)).foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 8).frame(height: 28)
                    .background(n == discussion.navigation.slashIndex ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            // "/draw": this Mac's picture model draws the words as typed (Pictures.direct), listed while it can.
            if discussion.navigation.drawSlash != nil {
                Button(action: { if let editor = discussion.navigation.mentionEditor { pickDraw(editor) } }) {
                    HStack(spacing: 8) {
                        Image(systemName: "paintbrush.pointed").font(.system(size: 11)).frame(width: 18, height: 18)
                        Text(L("그림 그리기", "Draw a picture")).font(.system(size: 13))
                        Text("/draw  /그림").font(.system(size: 11).monospaced()).foregroundColor(.secondary)
                        Spacer()
                        Text(L("이 Mac의 그림 모델이 그대로 그려요", "This Mac's picture model draws it as typed")).font(.system(size: 11)).foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 8).frame(height: 28)
                    .background(discussion.navigation.slashIndex >= list.count ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Text(L("Enter나 Tab으로 고르기 · Esc 닫기 · 이 메시지에만 적용돼요", "Return or Tab to pick · Esc to close · for this message only"))
                .font(.system(size: 10)).foregroundColor(.secondary).padding(.horizontal, 8).padding(.top, 2)
        }
        .padding(4)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private func slashChanged(_ editor: NSTextView) {
        let menu = discussion.navigation.mentionQuery == nil
            ? Route.slashMenu(editor.string, cursor: editor.selectedRange().location, offered: discussion.routeChoices) : nil
        let draw = discussion.navigation.mentionQuery == nil && DrawPanel.available(discussion) ? DrawPanel.slash(editor.string, cursor: editor.selectedRange().location) : nil
        if menu?.query != discussion.navigation.slashMenu?.query || draw?.query != discussion.navigation.drawSlash?.query { discussion.navigation.slashIndex = 0 }
        discussion.navigation.slashMenu = menu
        discussion.navigation.drawSlash = draw
        // "/draw …" in the box: the option panel reads it as it is typed; Esc closed it until the box holds another message.
        let typed = DrawPanel.available(discussion) && draw == nil ? DrawPanel.typed(editor.string) : nil
        let opened = typed != nil
        if !opened { discussion.navigation.drawClosed = false }
        if opened && typed != discussion.navigation.drawText { discussion.navigation.drawIndex = 0 }
        discussion.navigation.drawText = opened ? typed : nil
    }

    private func pickDraw(_ editor: NSTextView) {
        guard let menu = discussion.navigation.drawSlash else { return }
        discussion.navigation.slashMenu = nil; discussion.navigation.drawSlash = nil
        let range = NSRange(location: menu.location, length: 1 + (menu.query as NSString).length)
        guard NSMaxRange(range) <= (editor.string as NSString).length else { return }
        let after = NSMaxRange(range) < (editor.string as NSString).length
        let token = "/draw" + (after ? "" : " ")
        if editor.shouldChangeText(in: range, replacementString: token) {
            editor.replaceCharacters(in: range, with: token)
            editor.didChangeText()
        }
        // Past the space already there, and the "/" list stays shut on the word just picked (as pickSlash); the panel opens.
        if after { editor.setSelectedRange(NSRange(location: menu.location + (token as NSString).length + 1, length: 0)) }
        discussion.navigation.slashMenu = nil; discussion.navigation.drawSlash = nil
        discussion.navigation.drawText = DrawPanel.typed(editor.string)
        editor.window?.makeFirstResponder(editor)
    }

    private func pickSlash(_ choice: RouteChoice, _ editor: NSTextView) {
        guard let menu = discussion.navigation.slashMenu else { return }
        discussion.navigation.slashMenu = nil
        let range = NSRange(location: menu.location, length: 1 + (menu.query as NSString).length)
        guard NSMaxRange(range) <= (editor.string as NSString).length else { return }
        // Keep a space already there after the word instead of doubling it.
        let after = NSMaxRange(range) < (editor.string as NSString).length
            && CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar((editor.string as NSString).character(at: NSMaxRange(range))) ?? "x")
        let token = "/" + (Route.words(choice).first ?? "") + (after ? "" : " ")
        if editor.shouldChangeText(in: range, replacementString: token) {
            editor.replaceCharacters(in: range, with: token)
            editor.didChangeText()
        }
        if after { editor.setSelectedRange(NSRange(location: menu.location + (token as NSString).length + 1, length: 0)) }
        discussion.navigation.slashMenu = nil
        editor.window?.makeFirstResponder(editor)
    }

    // Opens, narrows or closes the list as the text after @ changes; colors the picked names.
    private func mentionChanged(_ editor: NSTextView) {
        discussion.navigation.mentionEditor = editor
        defer { colorMentions(editor); slashChanged(editor) }
        guard discussion.configuration.mode == 0 else { discussion.navigation.mentionQuery = nil; return }
        let text = editor.string as NSString
        let cursor = editor.selectedRange().location
        var at: Int?
        var i = cursor - 1
        while i >= 0 && cursor - i <= 24 {
            let c = text.character(at: i)
            if c == 64 { at = i; break }       // @
            if c == 10 { break }               // a new line ends the search
            i -= 1
        }
        guard let at, at == 0 || CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(text.character(at: at - 1)) ?? " ") else {
            discussion.navigation.mentionQuery = nil; return
        }
        // Right after a name already picked: no list.
        let tail = text.substring(from: at)
        for id in discussion.draftMentions {
            if let account = discussion.model.accounts.first(where: { $0.id == id }), tail.hasPrefix("@" + discussion.label(account)) {
                discussion.navigation.mentionQuery = nil; return
            }
        }
        let query = text.substring(with: NSRange(location: at + 1, length: cursor - at - 1))
        if query != discussion.navigation.mentionQuery { discussion.navigation.mentionIndex = 0 }
        discussion.navigation.mentionLocation = at
        discussion.navigation.mentionQuery = query
        if discussion.picks.mentionCandidates().isEmpty { discussion.navigation.mentionQuery = nil }
    }

    private func mentionKey(_ event: NSEvent, _ editor: NSTextView) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        if event.keyCode == 51, flags.isEmpty, editor.selectedRange().length == 0 {
            // ⌫ right after a picked name removes the whole name and the pick.
            let text = editor.string as NSString
            let cursor = editor.selectedRange().location
            for id in discussion.draftMentions {
                guard let account = discussion.model.accounts.first(where: { $0.id == id }) else { continue }
                for token in ["@" + discussion.label(account) + " ", "@" + discussion.label(account)] {
                    let length = (token as NSString).length
                    if cursor >= length, text.substring(with: NSRange(location: cursor - length, length: length)) == token {
                        let range = NSRange(location: cursor - length, length: length)
                        if editor.shouldChangeText(in: range, replacementString: "") {
                            editor.replaceCharacters(in: range, with: "")
                            editor.didChangeText()
                        }
                        if !(editor.string.contains("@" + discussion.label(account))) { discussion.draftMentions.removeAll { $0 == id } }
                        return true
                    }
                }
            }
            return false
        }
        // Shift too: Shift+Return keeps making a new line.
        if discussion.navigation.slashMenu != nil || discussion.navigation.drawSlash != nil, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           discussion.navigation.mentionQuery == nil {
            let choices = discussion.navigation.slashMenu?.choices ?? []
            let count = choices.count + (discussion.navigation.drawSlash == nil ? 0 : 1)
            switch event.keyCode {
            case 36, 76, 48:                              // Return, Enter, Tab
                let n = min(discussion.navigation.slashIndex, count - 1)
                if n < choices.count { pickSlash(choices[n], editor) } else { pickDraw(editor) }
                return true
            case 125: discussion.navigation.slashIndex = min(discussion.navigation.slashIndex + 1, count - 1); return true   // ↓
            case 126: discussion.navigation.slashIndex = max(discussion.navigation.slashIndex - 1, 0); return true            // ↑
            case 53: discussion.navigation.slashMenu = nil; discussion.navigation.drawSlash = nil; return true               // Esc
            default: return false
            }
        }
        // The /draw panel: Tab fills the option name being typed, ↑↓ moves among them, Esc closes the panel.
        if let text = discussion.navigation.drawText, !discussion.navigation.drawClosed, flags.isEmpty, !event.modifierFlags.contains(.shift) {
            let list = DrawPanel.read(text).completions
            switch event.keyCode {
            case 48 where !list.isEmpty: DrawPanel.complete(list[min(discussion.navigation.drawIndex, list.count - 1)], editor); return true   // Tab
            case 125 where !list.isEmpty: discussion.navigation.drawIndex = min(discussion.navigation.drawIndex + 1, list.count - 1); return true       // ↓
            case 126 where !list.isEmpty: discussion.navigation.drawIndex = max(discussion.navigation.drawIndex - 1, 0); return true                    // ↑
            case 53: discussion.navigation.drawClosed = true; return true                                                                     // Esc
            default: break
            }
        }
        guard discussion.navigation.mentionQuery != nil, flags.isEmpty else { return false }
        let list = discussion.picks.mentionCandidates()
        guard !list.isEmpty else { return false }
        switch event.keyCode {
        case 36, 76, 48:                                  // Return, Enter, Tab
            pickMention(list[min(discussion.navigation.mentionIndex, list.count - 1)], editor); return true
        case 125: discussion.navigation.mentionIndex = min(discussion.navigation.mentionIndex + 1, list.count - 1); return true   // ↓
        case 126: discussion.navigation.mentionIndex = max(discussion.navigation.mentionIndex - 1, 0); return true                // ↑
        case 53: discussion.navigation.mentionQuery = nil; return true                                                // Esc
        default:
            if let key = event.charactersIgnoringModifiers, let n = Int(key), (1...list.count).contains(n) {
                pickMention(list[n - 1], editor); return true
            }
            return false
        }
    }

    private func pickMention(_ account: Account, _ editor: NSTextView) {
        let cursor = editor.selectedRange().location
        let start = discussion.navigation.mentionLocation
        guard start <= cursor, cursor <= (editor.string as NSString).length else { return }
        if !discussion.draftMentions.contains(account.id) { discussion.draftMentions.append(account.id) }
        discussion.navigation.mentionQuery = nil
        let range = NSRange(location: start, length: cursor - start)
        let token = "@" + discussion.label(account) + " "
        if editor.shouldChangeText(in: range, replacementString: token) {
            editor.replaceCharacters(in: range, with: token)
            editor.didChangeText()
        }
        editor.window?.makeFirstResponder(editor)
    }

    private func colorMentions(_ editor: NSTextView) {
        guard !editor.hasMarkedText(), let storage = editor.textStorage else { return }
        let plain: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.textColor]
        let whole = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes(plain, range: whole)
        for id in discussion.draftMentions {
            guard let account = discussion.model.accounts.first(where: { $0.id == id }) else { continue }
            let token = "@" + discussion.label(account)
            var search = NSRange(location: 0, length: storage.length)
            while true {
                let found = (storage.string as NSString).range(of: token, options: [], range: search)
                if found.location == NSNotFound { break }
                storage.addAttributes([.foregroundColor: NSColor.controlAccentColor, .font: NSFont.systemFont(ofSize: 14, weight: .semibold)], range: found)
                let next = found.location + found.length
                search = NSRange(location: next, length: storage.length - next)
            }
        }
        storage.endEditing()
        editor.typingAttributes = plain
    }

    private var plusMenu: some View {
        Menu {
            Button(L("파일 첨부", "Attach files")) { discussion.chooseFiles() }
            Button(L("폴더 연결 (모든 권한)", "Link folder (full access)")) { discussion.chooseMaterials(folder: true) }
            if discussion.configuration.mode == 0 {
                Button(L("새 프로젝트… (Git·GitHub)", "New project… (Git and GitHub)")) { discussion.newProjectFromMenu() }
                if discussion.current.workspace?.project == nil {
                    Button(L("문서 프로젝트 연결… (논문·슬라이드, Git 없음)", "Documents project… (papers and slides, no Git)")) { discussion.linkDocumentsProject() }
                }
                if discussion.current.workspace?.project != nil || discussion.current.workspace?.roots.contains(where: \.directory) == true {
                    Button(discussion.current.workspace?.isFullAuto == true ? L("완전 자동 끄기 (카드로 확인)", "Turn off full auto (confirm with cards)") : L("완전 자동 켜기", "Turn on full auto")) { discussion.toggleFullAuto() }
                }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 15, weight: .medium))
                .frame(width: 28, height: 28)
                .background(Circle().strokeBorder(Color.primary.opacity(0.15)))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .foregroundColor(.secondary)
        .accessibilityLabel(L("첨부", "Attach"))
        .help(L("사진·파일·폴더 첨부", "Attach photos, files or folders"))
        .disabled(discussion.running || discussion.importingMaterials)
    }

    // Messages sent while this chat answers: the ones the answer may still read, then the queue (sent together at the end).
    private var waitingList: some View {
        let queued = discussion.current.queued ?? [], steering = discussion.steering[discussion.currentID] ?? []
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "tray.full").foregroundColor(.secondary)
                Text(queued.contains { $0.replyTo != nil } ? L("대기 중 \(queued.count)개 · 답변이 끝나면 순서대로 전송", "\(queued.count) waiting · sent in order when the answer ends") : queued.isEmpty ? L("답에 바로 전달 중 \(steering.count)개", "\(steering.count) being delivered live")
                     : L("대기 중 \(queued.count)개 · 답이 끝나면 한 번에 보내요", "\(queued.count) waiting · sent together when the answer ends"))
                    .font(.system(size: 12, weight: .medium)).foregroundColor(.secondary)
                Spacer()
                if !queued.isEmpty {
                    Button(discussion.running ? L("멈추고 지금 보내기", "Stop and send now") : L("지금 보내기", "Send now")) { discussion.sendQueueNow() }
                        .buttonStyle(.link).font(.system(size: 12))
                        .disabled(discussion.stopping || (!discussion.running && discussion.answeringCount >= Discussion.maxRunning))
                }
            }
            ForEach(steering, id: \.message.id) { pair in
                HStack(spacing: 6) {
                    Image(systemName: "arrow.turn.down.right").font(.system(size: 10)).foregroundColor(.secondary)
                    Text(pair.message.includingReview(pair.message.text)).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                    Spacer()
                    Text(L("AI가 읽으면 이 답에 반영돼요", "Read into this answer when the AI gets to it")).font(.system(size: 11)).foregroundColor(.secondary)
                }
            }
            ForEach(Array(queued.enumerated()), id: \.element.id) { n, message in
                HStack(spacing: 6) {
                    Text("\(n + 1).").font(.system(size: 12)).foregroundColor(.secondary)
                    if !(message.images ?? []).isEmpty { Image(systemName: "photo").font(.system(size: 11)).foregroundColor(.secondary) }
                    Text((message.replyTo.map { "↩ " + $0.name + " · " + $0.preview + " — " } ?? "") + message.includingReview(message.text)).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                    Spacer()
                    Button(action: { discussion.editQueued(message.id) }) { Image(systemName: "pencil") }
                        .buttonStyle(.plainHit).foregroundColor(.secondary)
                        .help(L("입력창으로 꺼내서 고치기", "Back into the message box to change it"))
                    Button(action: { discussion.removeQueued(message.id) }) { Image(systemName: "xmark") }
                        .buttonStyle(.plainHit).foregroundColor(.secondary)
                        .help(L("대기 중인 메시지 지우기", "Remove the waiting message"))
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    }

    private var queueButton: some View {
        Button(action: { discussion.send() }) {
            Image(systemName: "arrow.up").font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white).frame(width: 30, height: 30)
        }
        .buttonStyle(.plainHit)
        .background(Color.accentColor, in: Circle())
        .accessibilityLabel(L("보내기 (답이 끝나면 이어서)", "Send (after this answer)"))
        .help(L("답하는 중이에요. 지금 답에 전달하거나, 끝나면 이어서 보내요 (Enter)", "Still answering: passed into this answer, or sent when it ends (Enter)"))
        .keyboardShortcut(.return, modifiers: .command)
    }

    @ViewBuilder private var composerAction: some View {
        if discussion.running && discussion.canSend { queueButton }
        if discussion.running && discussion.debateCancellation != nil {
            Button(action: { discussion.stopDebate() }) {
                Image(systemName: "stop.fill").font(.system(size: 11, weight: .semibold))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plainHit)
            .background(Color.secondary.opacity(0.18), in: Circle())
            .accessibilityLabel(L("중지", "Stop"))
            .help(L("응답 중지", "Stop responding"))
            .disabled(discussion.stopping)
        } else if discussion.running {
            ProgressView().controlSize(.small).frame(width: 30, height: 30)
        } else {
            Button(action: { discussion.send() }) {
                Image(systemName: "arrow.up").font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white).frame(width: 30, height: 30)
            }
            .buttonStyle(.plainHit)
            .background(!discussion.canSend
                        ? Color.secondary.opacity(0.3) : Color.accentColor, in: Circle())
            .accessibilityLabel(L("보내기", "Send"))
            .help(discussion.answeringCount >= Discussion.maxRunning
                  ? L("동시에 \(Discussion.maxRunning)개 대화까지 답할 수 있어요. 하나가 끝나면 보낼 수 있어요.",
                      "Up to \(Discussion.maxRunning) chats can answer at once. Send when one finishes.")
                  : L("전송 (Enter)", "Send (Enter)"))
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!discussion.canSend)
        }
    }

    private var collaborationControls: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            HStack {
                ForEach(discussion.model.accounts.filter { $0.isCloud || discussion.model.localEnabled }, id: \.id) { account in
                    HStack(spacing: 3) {
                        Toggle(discussion.label(account), isOn: Binding(
                            get: { discussion.configuration.accountIDs?.contains(account.id) ?? false },
                            set: { enabled in discussion.configure { config in
                                var selected = config.accountIDs ?? []
                                selected.removeAll { $0 == account.id }
                                // A local model takes the place of the other one checked (only one fits in memory).
                                if enabled && account.isLocal {
                                    selected.removeAll { id in discussion.model.accounts.contains { $0.id == id && $0.isLocal } }
                                }
                                if enabled { selected.append(account.id) }
                                config.accountIDs = selected
                            } }))
                        Button(action: { discussion.configure { $0.leaderAccountID = account.id; $0.leader = account.provider } }) {
                            Image(systemName: discussion.configuration.leaderAccountID == account.id ? "crown.fill" : "crown")
                        }.buttonStyle(.plainHit).help(L("대표로 지정", "Make moderator"))
                    }.padding(5).background(Color.secondary.opacity(0.1)).cornerRadius(6)
                    .aiColorMenu(account.provider)
                }
            }.toggleStyle(.checkbox)
        }.disabled(discussion.running || discussion.importingMaterials)
    }

    // Who answers: automatic (most usage left), or the accounts checked for this chat. Two or more checked: in a
    // plain chat all answer every message at the same time; in a project chat one works (the lead) and the others
    // review its changes. @ in a message calls others for that message only.
    // How the next message is answered: the app decides (automatic), or the way picked here, for that message only.
    private var routeChip: some View {
        let picked = discussion.pickedRoute
        return Menu {
            Button((picked == nil ? "✓ " : "") + L("자동 (앱이 판단)", "Automatic (the app decides)")) { discussion.pickedRoute = nil }
            Divider()
            ForEach(discussion.routeChoices, id: \.self) { choice in
                Button((picked == choice ? "✓ " : "") + choice.title + "  /" + (Route.words(choice).first ?? "")) {
                    discussion.pickedRoute = choice
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: picked?.icon ?? "wand.and.stars").font(.system(size: 11))
                Text(picked?.title ?? L("자동", "Auto"))
            }
            .font(.system(size: 12))
            .foregroundColor(picked == nil ? .secondary : .accentColor)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("이 메시지를 어떻게 답할지 고르기. 보내면 다시 자동이 돼요. 메시지 앞에 /work(/w), /meet(/m) 처럼 써도 돼요. / 만 치면 목록이 나와요.",
                "How to answer this message. Back to automatic after sending. You can also start the message with /work (/w), /meet (/m)… Type / for the list."))
    }

    // The four pickers' look: the picker's own icon, then Auto (gray) or what was picked (accent).
    private func chipLabel(_ icon: String, _ title: String, picked: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 11))
            Text(title).lineLimit(1)
        }
        .font(.system(size: 12))
        .foregroundColor(picked ? .accentColor : .secondary)
    }

    // Who answers. Auto shows only "Auto": the app picks (the tooltip says who it would be now); usage is in the menu.
    private var accountChip: some View {
        let config = discussion.configuration
        let members = discussion.picks.memberIDs
        let project = discussion.current.workspace?.project != nil
        let crew = discussion.picks.crew(project: project)
        let next = discussion.picks.soloNext
        let lock = discussion.current.enterpriseLock
        let spent = ChosenSpent.check(config.soloAccountID, accounts: discussion.model.accounts, usage: discussion.model.latestUsage, lock: lock)
        func name(_ id: String) -> String { discussion.model.accounts.first { $0.id == id }.map { discussion.label($0) } ?? id }
        return Menu {
            Button((members.isEmpty ? "✓ " : "") + L("자동 (남은 사용량 기준)", "Automatic (most usage left)")) { discussion.pickAccountAuto(room: discussion.currentID) }
            Divider()
            Text(project ? L("여러 명 체크: 한 명이 작업하고 나머지가 검수해요", "Check several: one works, the others review")
                         : L("여러 명 체크: 모두 함께 답해요", "Check several: they all answer"))
            // Accounts switched off in Settings are not picked automatically, but may be checked here.
            ForEach(discussion.model.accounts, id: \.id) { account in
                Button((members.contains(account.id) ? "✓ " : "") + discussion.label(account) + " · "
                       + AutoPick.usageLine(discussion.model.latestUsage[account.id])) {
                    discussion.toggleMember(account.id, room: discussion.currentID)
                }
                .disabled(!Enterprise.permits(account, lock: lock))   // an Enterprise chat: personal accounts cannot take part
            }
            if members.count >= 2 {
                Divider()
                Menu(L("작업 담당", "Who does the work")) {
                    Button((config.leadID == nil ? "✓ " : "") + L("자동 (앱이 정하고 유지)", "Automatic (the app picks and keeps one)")) {
                        discussion.configure { $0.leadID = nil }
                    }
                    ForEach(members.filter { id in !project || discussion.model.accounts.contains { $0.id == id && $0.isCloud } }, id: \.self) { id in
                        Button((config.leadID == id ? "✓ " : "") + name(id)) { discussion.configure { $0.leadID = id } }
                    }
                }
            }
            Divider()
            if let lock {
                Text(lock.isPersonal ? L("🔒 개인 방 (해제할 수 없어요)", "🔒 Personal chat (cannot be undone)")
                                     : L("🔒 \(lock.name) Enterprise 방 (해제할 수 없어요)", "🔒 \(lock.name) Enterprise chat (cannot be undone)"))
            } else {
                EnterpriseLockButtons(discussion: discussion, room: discussion.currentID)
            }
        } label: {
            // A menu label keeps a single text view, so the name and usage are one concatenated Text.
            if let crew, project {
                (Text(Image(systemName: "person.2")) + Text(" " + L("작업 ", "Work ")).foregroundColor(.secondary) + Text(name(crew.lead)).foregroundColor(.primary)
                 + Text(" · " + L("검수 ", "Review ")).foregroundColor(.secondary) + Text(crew.others.map(name).joined(separator: ", ")).foregroundColor(.primary))
                    .font(.system(size: 12))
            } else if let crew {
                (Text(Image(systemName: "person.2")) + Text(" " + ([crew.lead] + crew.others).map(name).joined(separator: " + ")).foregroundColor(.primary))
                    .font(.system(size: 12))
            } else if members.count >= 2 {
                (Text(Image(systemName: "person.2")) + Text(" " + members.map(name).joined(separator: " + ")).foregroundColor(.secondary))
                    .font(.system(size: 12))
            } else {
                let side = lock.map { $0.isPersonal ? L("개인 · ", "Personal · ") : "Enterprise · " } ?? ""
                // Picked by hand and out (a limit at 0%): its reset time next to its name; a message gets that note, nothing runs.
                let resets = members.count == 1 ? spent.map { " · " + L("\(ChatTime.stamp($0.resets)) 풀림", "resets \(ChatTime.stamp($0.resets))") } ?? "" : ""
                chipLabel("person.crop.circle", side + (members.isEmpty ? L("자동", "Auto") : name(members[0]) + resets), picked: !members.isEmpty)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help((members.isEmpty ? L("지금 자동이면: ", "Automatic now: ") + (next.map { discussion.label($0) } ?? L("쓸 수 있는 계정 없음", "No account available")) + "\n" : "")
              + (members.count == 1 ? spent.map { ChosenSpent.note(discussion.label($0.account), resets: $0.resets, weekly: $0.weekly) + "\n" } ?? "" : "")
              + L("답할 AI: 자동이면 두 한도가 모두 \(Int(AutoPick.threshold))% 이상 남은 계정 중 리셋 전에 버려질 몫이 큰 계정(주간 남은 양 ÷ 리셋까지 남은 날)부터 써요. 직전 계정은 \(Int(AutoPick.threshold))% 이상이면 그대로 쓰고, 새 메시지에서 다른 계정이 2배 넘게 여유로울 때만 바꿔요. 여러 명을 체크하면 일반 채팅에서는 모두 동시에 답하고, 프로젝트 채팅에서는 한 명이 작업하고 나머지가 바뀐 내용을 검수해요 (@는 그 메시지에만 적용). 직접 고른 계정은 한도가 0%일 때만 쉬어요.",
                "Who answers: automatic picks, among accounts with at least \(Int(AutoPick.threshold))% of both limits left, the one that would throw away the most at its reset (weekly left ÷ days to the reset). The last account stays while it keeps \(Int(AutoPick.threshold))%; a new message moves only to one with over twice its room. Check several: in a plain chat they all answer at the same time; in a project chat one works and the others review its changes (@ applies to one message only). An account you pick waits only when a limit is at 0%."))
    }

    // The account picked by hand (one only), whose model the chat may pick.
    private var pickedAccount: Account? {
        discussion.configuration.soloAccountID.flatMap { id in discussion.model.accounts.first { $0.id == id } }
    }

    // The model, only once one account is picked by hand (a model belongs to an account's kind and plan). Auto: the
    // account's setting in Settings by AI. Kept until changed; picking another account or Auto sets it back to Auto.
    @ViewBuilder private var modelChip: some View {
        let account = pickedAccount
        if let account, account.isCloud {
            let room = discussion.currentID
            let picked = discussion.configuration.model
            CloudModelPicker(account: account, picked: picked,
                             autoTitle: L("자동 (AI별 설정)", "Automatic (Settings by AI)"),
                             choose: { discussion.pickModel($0, room: room) }) { title in
                chipLabel("cpu", title, picked: picked != nil)
                    .frame(minHeight: 22)
            }
            .id(room)
            .help(L("이 채팅에서 쓸 모델", "Model for this chat"))
        } else {
            localModelChip(account)
        }
    }

    private func localModelChip(_ account: Account?) -> some View {
        let picked = account == nil ? nil : discussion.configuration.model
        let choices = account.map { modelChoices.choices($0) } ?? []
        let title = picked.map { p in choices.first { $0.id == p }?.title ?? p } ?? L("자동", "Auto")
        let local = account.map(ModelHub.isLocalAI) == true ? modelChoices.memory : nil
        return Menu {
            if let local {
                ForEach(ModelMemoryText.header(local), id: \.self) { Text($0) }
                Divider()
            }
            Button((picked == nil ? "✓ " : "") + L("자동 (Settings의 AI별 설정)", "Automatic (Settings by AI)")) { discussion.pickModel(nil, room: discussion.currentID) }
            if !choices.isEmpty { Divider() }
            let text = choices.filter { ChatModelChoices.pictureModel($0.id) == nil }, pictures = choices.filter { ChatModelChoices.pictureModel($0.id) != nil }
            ForEach(text, id: \.id) { choice in
                Button((picked == choice.id ? "✓ " : "") + (local.map { ModelMemoryText.line(choice, $0) } ?? choice.title)) { discussion.pickModel(choice.id, room: discussion.currentID) }
            }
            if local != nil {
                Divider()
                Text(ModelMemoryText.legend)
            }
            // Picture models: picked, the chat's messages are drawn as written (like /draw); the AIs' pictures follow
            // Settings by AI (Illuminati's picture maker).
            if !pictures.isEmpty {
                Divider()
                Text(L("그림 모델: 고르면 이 방 메시지를 그대로 그려요", "Picture models: picked, this chat's messages are drawn as written"))
                ForEach(pictures, id: \.id) { choice in
                    Button((picked == choice.id ? "✓ " : "") + choice.title + (ModelHub.pictureModel(.imageDraw).map { ChatModelChoices.picturePrefix + $0.repo == choice.id } == true ? L(" · 기본", " · default") : "")) {
                        discussion.pickModel(choice.id, room: discussion.currentID)
                    }
                }
                Text(L("어느 AI에서든 /draw 프롬프트: 기본 그림 모델이 바로 그려요", "/draw prompt in any chat: the default picture model draws it"))
            }
        } label: { chipLabel("cpu", title, picked: picked != nil) }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        // Read just before the menu opens (the pointer reaches the chip first), so its numbers are the Mac's now.
        .onHover { inside in if inside, let account, ModelHub.isLocalAI(account) { modelChoices.readMemory() } }
        .onAppear { if let account, ModelHub.isLocalAI(account) { modelChoices.readMemory() } }
        // The chip stays on screen while the AI chip changes, so switching to Illuminati reads too (a click with no hover).
        .onChange(of: account?.id) { _ in if let account, ModelHub.isLocalAI(account) { modelChoices.readMemory() } }
        .disabled(account == nil || account.map { $0.isLocal && !ModelHub.isLocalAI($0) } == true)
        .help(account == nil ? L("모델: 계정을 하나 고르면 그 계정의 모델을 정할 수 있어요", "Model: pick one account to choose its model")
              : L("이 채팅에서 쓸 모델. 계정을 바꾸거나 자동으로 돌리면 모델도 자동이 돼요.", "The model for this chat. Changing the account, or setting it to automatic, sets the model back to automatic."))
    }

    // How hard this chat's answers think. Auto: the account's setting, else medium for chats and higher for work. A level
    // the model does not take runs at the highest one it does (ModelHub.efforts).
    private var effortChip: some View {
        let account = pickedAccount, picked = discussion.configuration.effort
        let levels = ModelHub.efforts(account, model: discussion.configuration.model)
        return Menu {
            Button((picked == nil ? "✓ " : "") + L("자동 (일에 맞게)", "Automatic (by the work)")) { discussion.pickEffort(nil, room: discussion.currentID) }
            Divider()
            ForEach(levels, id: \.self) { level in
                Button((picked == level ? "✓ " : "") + ModelHub.effortTitle(level)) { discussion.pickEffort(level, room: discussion.currentID) }
            }
        } label: { chipLabel("brain", ModelHub.effortTitle(levels.isEmpty ? nil : picked), picked: picked != nil && !levels.isEmpty) }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(levels.isEmpty)
        .help(levels.isEmpty ? L("thinking: 이 모델은 모델이 정해요", "Thinking: this model decides it itself")
              : L("이 채팅의 thinking. 자동이면 일반 답은 중간, 작업·검수는 높게. 모델이 못 받는 단계면 받는 가장 높은 단계로 내려요.",
                  "Thinking for this chat. Automatic: medium for answers, higher for work and review. A level the model lacks runs at the highest it takes."))
    }

    // Mode 4: every account votes unless unchecked (two-Mac MLX models never: they start only when asked by name); the
    // crown drafts the choices when none are listed.
    private var voteControls: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            HStack {
                ForEach(discussion.model.accounts.filter { !ModelHub.pairEntry($0) }, id: \.id) { account in
                    let config = discussion.configuration
                    let moderator = config.leaderAccountID ?? discussion.model.accounts.first { $0.provider == config.leader }?.id
                    HStack(spacing: 3) {
                        Toggle(discussion.label(account), isOn: Binding(
                            get: { !(discussion.configuration.voteSkippedIDs ?? []).contains(account.id) },
                            set: { enabled in discussion.configure { config in
                                var skipped = config.voteSkippedIDs ?? []
                                skipped.removeAll { $0 == account.id }
                                if !enabled { skipped.append(account.id) }
                                config.voteSkippedIDs = skipped
                            } }))
                        Button(action: { discussion.configure { $0.leaderAccountID = account.id; $0.leader = account.provider } }) {
                            Image(systemName: moderator == account.id ? "crown.fill" : "crown")
                        }.buttonStyle(.plainHit).help(L("대표로 지정 (선택지를 적지 않았을 때 선택지를 만듦)", "Make moderator (drafts the choices when none are listed)"))
                    }.padding(5).background(Color.secondary.opacity(0.1)).cornerRadius(6)
                    .aiColorMenu(account.provider)
                }
            }.toggleStyle(.checkbox)
        }.disabled(discussion.running || discussion.importingMaterials)
    }

    private var sequentialControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(discussion.configuration.order, id: \.rawValue) { provider in
                    HStack(spacing: 3) {
                        Toggle(provider.title, isOn: Binding(
                            get: { discussion.configuration.participants.contains(provider) },
                            set: { discussion.setParticipation(provider, enabled: $0) }))
                            .aiColorMenu(provider)
                        Menu {
                            Button(L("대표로 지정", "Make moderator")) {
                                discussion.configure { $0.leader = provider }
                            }
                            .disabled(!discussion.configuration.participants.contains(provider))
                        } label: {
                            if discussion.configuration.leader == provider {
                                Image(systemName: "crown.fill")
                                    .foregroundColor(.accentColor)
                            } else {
                                Image(systemName: "chevron.down").font(.caption2)
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help(L("대표 선택", "Choose moderator"))
                        Image(systemName: "line.3.horizontal")
                            .foregroundColor(.secondary)
                            .frame(width: 22, height: 24)
                            .contentShape(Rectangle())
                            .help(L("끌어서 발언 순서 변경", "Drag to reorder speakers"))
                            .accessibilityLabel(provider.title + L(" 순서 이동", " reorder handle"))
                            .onDrag {
                                guard !discussion.running else { return NSItemProvider() }
                                discussion.navigation.draggingProvider = provider
                                discussion.navigation.draggingConversationID = discussion.currentID
                                return NSItemProvider(object: provider.rawValue as NSString)
                            }
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.08))
                    .cornerRadius(6)
                    .onDrop(of: [UTType.text], delegate: ParticipantDropDelegate(discussion: discussion, target: provider))
                }
                Spacer(minLength: 0)
            }
            .toggleStyle(.checkbox)

        }
        .disabled(discussion.running || discussion.importingMaterials)
    }
    // A team mode's settings, opened from the chip in the message box.
    private var teamSettings: some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(ModeChangeMarker.name(discussion.configuration.mode)).font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 8)
                    if discussion.configuration.mode <= 2 {
                        Menu {
                            Picker(L("AI마다 최대 발언", "Maximum turns per AI"), selection: Binding(
                                get: { discussion.configuration.turnsPerAI ?? 4 },
                                set: { limit in discussion.configure { $0.turnsPerAI = limit } })) {
                                ForEach(2...10, id: \.self) { limit in
                                    Text(L("\(limit)회", "\(limit) turns")).tag(limit)
                                }
                            }
                        } label: {
                            Text(L("AI마다 \(discussion.configuration.turnsPerAI ?? 4)회", "\(discussion.configuration.turnsPerAI ?? 4) turns each"))
                        }
                        .fixedSize()
                        .disabled(discussion.running || discussion.importingMaterials)
                    }
                    if discussion.configuration.mode != 3 {
                        Menu {
                            Picker(L("AI 발언 길이", "Length of each AI turn"), selection: Binding(
                                get: { SpeechLength.clamp(discussion.configuration.speechLength) },
                                set: { length in discussion.configure { $0.speechLength = length } })) {
                                ForEach(SpeechLength.all, id: \.self) { length in
                                    Text(SpeechLength.name(length)).tag(length)
                                }
                            }
                            Divider()
                            Text(L("기본은 제한 없음: AI가 근거와 예시를 필요한 만큼 써요. 화면에는 한 줄 요약과 최종 답이 보여요.",
                                   "No limit by default: each AI uses the evidence and examples its point needs. The chat shows one-line summaries and the final answer."))
                        } label: {
                            Text(SpeechLength.name(SpeechLength.clamp(discussion.configuration.speechLength)))
                        }
                        .fixedSize()
                        .disabled(discussion.running || discussion.importingMaterials)
                    }
                    Menu {
                        Text(L("1 토론: 대표가 논점을 맡기고 답을 정리합니다. 2 비판 토론: 반론·대안·실패 조건을 검증합니다. 3 협업: 선택 계정에 필요한 결과물 작업을 나누고 검토·통합합니다. 4 투표: 선택지를 한 줄에 하나씩 적으면 모든 계정이 서로 보지 않고 한 표씩 이유와 함께 던지고, 앱이 개표합니다.", "1 Discussion: moderator-led discussion and synthesis. 2 Critical debate: test objections, alternatives and failure cases. 3 Collaboration: assign work to selected accounts, cross-review and integrate deliverables. 4 Vote: list the choices one per line; every account casts one vote with its reason without seeing the others, and the app counts."))
                        if discussion.configuration.mode == 4 {
                            Text(L("연결된 모든 계정(개인·엔터프라이즈 포함)이 한 표씩 던져요. 체크를 끄면 빠져요. 선택지를 적지 않으면 대표(왕관)가 선택지를 만들고, 대표도 한 표만 던져요.", "Every connected account (personal and Enterprise) casts one vote; uncheck to leave one out. Without a list, the moderator (crown) drafts the choices and still gets one vote."))
                        } else if discussion.configuration.mode >= 2 {
                            Text(L("손잡이를 끌어 순서를 바꾸고, 이름 옆 메뉴에서 대표를 정하세요.", "Drag the handles to reorder. Use the menu beside a name to choose the moderator."))
                        }
                        if discussion.configuration.mode == 3 {
                            Text(L("첫 의견도 1회로 셉니다. 대표의 진행 판단과 마지막 정리는 발언 수에 포함하지 않습니다.", "The opening view counts as one turn. Moderator decisions and final synthesis do not count."))
                        }
                        if !discussion.current.turns.isEmpty && Discussion.availableModes.count > 1 {
                            Text(L("대화 중에도 방식을 바꿀 수 있어요. 다음 질문부터 적용돼요.", "You can switch modes mid-chat. It applies from the next message."))
                        }
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel(L("대화 방식 안내", "About this chat mode"))
                }
                HStack {
                    if let workspace = discussion.current.workspace {
                        Menu {
                            ForEach(workspace.roots, id: \.path) { root in
                                Button(root.path) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: root.path)]) }
                            }
                            Button(L("연결 끊기", "Disconnect")) { discussion.restartRoomSessions(disconnect: true) }
                        } label: { Text(L("연결 \(workspace.roots.count)개", "\(workspace.roots.count) links")) }
                        Picker(L("권한", "Access"), selection: Binding(get: { workspace.level }, set: { discussion.setWorkspaceLevel($0) })) {
                            ForEach(WorkspaceLevel.offered, id: \.self) { Text($0.title).tag($0) }
                        }.frame(width: 145)
                    }
                    if discussion.current.workspace?.level == .execute {
                        Text(L("Gemini는 개인 권한 설정에 따라 문서 도구·명령이 거절될 수 있습니다. 앱은 개인 설정을 넓히지 않습니다.", "Gemini document tools or commands may be denied by personal permission settings; the app does not widen them."))
                            .font(.caption).foregroundColor(.secondary)
                        Text(L("실행은 각 도구의 샌드박스·계정 정책을 따릅니다. 엔터프라이즈 ChatGPT의 승인 요청은 자동 승인하지 않습니다.", "Execution follows each tool’s sandbox and account policy. Enterprise ChatGPT approval requests are not auto-approved."))
                            .font(.caption).foregroundColor(.secondary)
                    }
                    if discussion.current.workspace == nil, let documents = discussion.current.documents, !documents.isEmpty {
                        Menu {
                            ForEach(documents) { document in
                                Text(document.name + " · \(document.units?.count ?? 1) parts")
                                if let notice = document.notice { Text(notice) }
                            }
                            Divider()
                            Button(L("자료 연결 해제", "Disconnect materials")) {
                                discussion.restartRoomSessions(disconnect: true)
                                discussion.sessionNote = L("다음 질문은 자료 없이 새 세션에서 시작합니다.", "Next question starts a fresh session without materials.")
                            }
                        } label: { Text(L("자료 \(documents.count)개", "\(documents.count) materials")) }
                    }
                    Spacer()
                    Menu {
                        Text(L("연결은 경로만 저장합니다. 필요한 내용은 AI가 요청할 때 읽어 참여 AI 회사에 전달합니다.", "Links store paths only. Requested file contents are sent to the participating AI provider on demand."))
                        Text(L("PDF는 페이지 이미지도 읽습니다. DOCX·PPTX는 텍스트·노트·삽입 이미지를 추출하며 원래 화면 배치를 완전히 재현하지는 않습니다.", "PDF pages include rendered images. DOCX/PPTX extract text, notes and embedded images; original layouts are not fully rendered."))
                        Text(L("세션 기록은 앱 전용 계정 폴더에 저장되고, 방을 삭제하면 이 방이 만든 세션 기록과 백업도 함께 지워져요. Gemini 자체 기록은 남아요.", "Session history is kept in the app's account folders. Deleting a chat also removes the sessions and backups it created. Gemini keeps its own history."))
                        Button(L("원본 자료로 세션 다시 시작", "Restart sessions from originals")) {
                            discussion.restartRoomSessions()
                            discussion.sessionNote = L("다음 질문에서 원본 자료와 대화로 다시 시작합니다.", "Next question rebuilds sessions from source materials and conversation.")
                        }
                    } label: { Image(systemName: "info.circle") }.fixedSize()
                }.disabled(discussion.running || discussion.importingMaterials)
                if discussion.importingMaterials { ProgressView(L("자료를 가져오는 중…", "Importing materials…")).controlSize(.small) }
                if discussion.configuration.mode == 3 {
                    Text(L("선택 계정 중 필요한 AI에게 작업을 배분합니다. 한 AI가 여러 작업을 맡을 수 있고 결과는 교차 검토합니다.", "Necessary tasks go to selected accounts. One AI can do multiple tasks; results are cross-reviewed.")).font(.caption).foregroundColor(.secondary)
                }
                if !discussion.sessionNote.isEmpty {
                    Text(discussion.sessionNote).font(.caption).foregroundColor(.secondary).lineLimit(2)
                }
                Text(L("참여 AI", "Participants")).font(.system(size: 11, weight: .medium)).foregroundColor(.secondary).padding(.top, 4)
                if discussion.configuration.mode == 3 {
                    collaborationControls
                } else if discussion.configuration.mode == 4 {
                    voteControls
                } else {
                    sequentialControls
                }
            }
            .padding(16)
            .frame(width: 520)
    }
}

private struct ParticipantDropDelegate: DropDelegate {
    let discussion: Discussion
    let target: Account.Provider

    func validateDrop(info: DropInfo) -> Bool {
        !discussion.running && discussion.navigation.draggingProvider != nil
            && discussion.navigation.draggingConversationID == discussion.currentID
    }

    func dropEntered(info: DropInfo) {
        guard validateDrop(info: info), let source = discussion.navigation.draggingProvider else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            discussion.moveProvider(source, to: target)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .move : .cancel)
    }

    func performDrop(info: DropInfo) -> Bool {
        guard validateDrop(info: info) else { return false }
        discussion.navigation.draggingProvider = nil
        discussion.navigation.draggingConversationID = nil
        return true
    }
}
