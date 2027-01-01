import SwiftUI
import AIChatRecords
import AILocalization

// The open chat's turns (ChatView.chat()): the scroll view, its jump-to-bottom button and paging in earlier turns.
// An extension, not its own view: the ScrollViewReader and the scroll view's identity (transcriptGeneration) stay ChatView's.
extension ChatView {
    var transcript: some View {
    ScrollViewReader { proxy in
      GeometryReader { viewport in
        let diffInput = TurnDiff.Input(discussion.current)
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                let conversation = discussion.current
                let busy = discussion.running || discussion.importingMaterials
                let accountLabels = Dictionary(discussion.model.accounts.map { ($0.id, discussion.label($0)) }, uniquingKeysWith: { first, _ in first })
                let chatFolder = ChatFolders.folder(discussion.currentID).path
                let found = discussion.navigation.findOpen ? Set(ChatFind.hits(conversation, discussion.navigation.findText).map(\.turn)) : []
                if conversation.turns.isEmpty {
                    Text(L("자료를 연결하고 협업 참여 계정을 선택하세요. 보기에서는 읽기만, 작성에서는 자동 백업 후 파일을 고치고 결과물을 만듭니다.", "Link materials and select collaboration accounts. View only reads; Write backs up linked files before editing and creating deliverables."))
                        .foregroundColor(.secondary)
                        .padding(.top, 40)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                }
                if discussion.configuration.mode == 1 && !conversation.summary.isEmpty {
                    DisclosureGroup(L("대화 요약 보기 (다음 질문 때 AI들이 읽는 내용)", "Conversation summary (context for the next question)")) {
                        Text(conversation.summary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    }
                    .font(.callout)
                    .foregroundColor(.secondary)
                }
                let hidden = max(0, conversation.turns.count - discussion.navigation.shownTurns)
                if hidden > 0 {
                    Button(action: { showEarlierTurns(proxy) }) {
                        Text(L("이전 대화 \(min(hidden, ChatNavigation.turnPage))턴 더 보기 · \(hidden)턴 숨김", "Show \(min(hidden, ChatNavigation.turnPage)) earlier turns · \(hidden) hidden"))
                            .font(.callout)
                    }
                    .buttonStyle(.link)
                    .frame(maxWidth: .infinity)
                    .background(GeometryReader { marker in
                        Color.clear.preference(key: TranscriptTopKey.self, value: marker.frame(in: .named(ChatViewSize.bottomID)).minY)
                    })
                }
                // Lazy, so a window resize re-lays out only the turns near the screen, not every shown turn.
                LazyVStack(alignment: .leading, spacing: 28) {
                    ForEach(Array(conversation.turns.enumerated()).dropFirst(hidden), id: \.element.id) { index, turn in
                        VStack(alignment: .leading, spacing: 28) {
                            if index > 0, (turn.mode ?? 1) != (conversation.turns[index - 1].mode ?? 1) || turn.modeVersion != conversation.turns[index - 1].modeVersion {
                                ModeChangeMarker(mode: turn.mode ?? 1, version: turn.modeVersion)
                            }
                            let last = index == conversation.turns.count - 1
                            if let day = Self.dayLine(conversation, index) {
                                Text(day)
                                    .font(.system(size: 12, weight: .medium)).foregroundColor(.secondary)
                                    .frame(maxWidth: .infinity)
                            }
                            TurnView(turn: turn, discussion: discussion, busy: busy,
                                     openEntries: discussion.navigation.openEntries.intersection((turn.entries + (turn.peerNotes ?? [])).map(\.id)),
                                     accountLabels: accountLabels, chatFolder: chatFolder, language: AppLanguage.current,
                                     askedTime: turn.askedAt.map { ChatTime.stamp($0) },
                                     answeredTime: (turn.answeredAt ?? (last && turn.askedAt == nil && turn.final != nil ? conversation.updatedAt : nil)).map { ChatTime.stamp($0) },
                                     wakeDetails: turn.isWake ? turn.wakeDetails(in: conversation.turns) : [],
                                     quote: turn.replyTo.map { discussion.line($0, in: conversation) },
                                     questions: turn.questions(in: conversation.turns),
                                     flash: discussion.navigation.replyTarget?.turn == turn.id ? discussion.navigation.replyTarget?.key : nil,
                                     last: last, diffTurns: turn.backupPath == nil ? [] : discussion.navigation.turnDiffs,
                                     highlight: found.contains(turn.id) ? discussion.findHighlight(turn: turn.id) : FindHighlight())
                                .equatable()
                                .environment(\.replyHighlight, discussion.navigation.replyTarget?.key)
                        }
                        .id(turn.id)
                    }
                }
                // Where the transcript ends, for the jump-to-bottom button (macOS 13 has no scroll position API).
                Color.clear.frame(height: 1).id(ChatViewSize.bottomID)
                    .background(GeometryReader { marker in
                        Color.clear.preference(key: TranscriptBottomKey.self, value: marker.frame(in: .named(ChatViewSize.bottomID)).maxY)
                    })
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 28).padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .coordinateSpace(name: ChatViewSize.bottomID)
        .task(id: diffInput) {
            let turns = await Task.detached(priority: .utility) { diffInput.read() }.value
            if !Task.isCancelled, discussion.currentID == diffInput.room, discussion.navigation.turnDiffs != turns {
                discussion.navigation.turnDiffs = turns
            }
        }
        .onPreferenceChange(TranscriptBottomKey.self) { end in
            let away = end > viewport.size.height + ChatViewSize.bottomSlack
            if away != discussion.navigation.awayFromBottom { withAnimation(.easeOut(duration: 0.15)) { discussion.navigation.awayFromBottom = away } }
        }
        .onPreferenceChange(TranscriptTopKey.self) { top in
            // The "show earlier" row came into view near the top: add the next page.
            discussion.navigation.earlierRowInView = top > -40 && top < viewport.size.height
            if discussion.navigation.reachedBottom && discussion.navigation.earlierRowInView { showEarlierTurns(proxy) }
        }
        // A new scroll view for each chat (the .id below), so it opens at the latest turn once,
        // instead of keeping the last chat's offset and landing in empty space.
        .onAppear { openAtLatestTurn(proxy) }
        .overlay(alignment: .bottom) {
            if let back = discussion.navigation.replyBack {
                Button(back.composing ? L("작성으로 돌아가기", "Back to composing") : L("답장으로 돌아가기", "Back to reply")) {
                    discussion.navigation.replyBack = nil
                    discussion.locate(back)
                }
                .buttonStyle(.borderedProminent).padding(.bottom, 10)
            } else if discussion.navigation.awayFromBottom {
                Button(action: { withAnimation { proxy.scrollTo(ChatViewSize.bottomID, anchor: .bottom) } }) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color(nsColor: .controlBackgroundColor)))
                        .overlay(Circle().stroke(Color.secondary.opacity(0.25)))
                        .shadow(color: .black.opacity(0.2), radius: 4, y: 1)
                }
                .buttonStyle(.plainHit).foregroundColor(.primary)
                .padding(.bottom, 10)
                .help(L("맨 아래로", "Scroll to bottom"))
                .accessibilityLabel(L("맨 아래로", "Scroll to bottom"))
                .transition(.opacity)
            }
        }
        // Only a new turn in the same chat: switching chats makes a new scroll view, which does not fire this.
        // Not animated, and once more after the lazy list has laid the new turn out: an animated jump
        // to a turn it knew only by estimate could stop in empty space until the next scroll.
        .onChange(of: discussion.navigation.jumpCount) { _ in scrollToJump(proxy) }
        .onChange(of: discussion.current.turns.count) { _ in
            guard discussion.navigation.replyBack == nil, let last = discussion.current.turns.last?.id else { return }
            proxy.scrollTo(last, anchor: .top)
            DispatchQueue.main.async { if discussion.current.turns.last?.id == last { proxy.scrollTo(last, anchor: .top) } }
        }
        // A new scroll view also when the window is reopened (showLatestTurns), so it opens at the latest turn again.
        .id("\(discussion.currentID)-\(discussion.navigation.transcriptGeneration)")
      }
    }
    }


    // The day above a turn when it starts a new day (turns from before times were saved have none).
    static func dayLine(_ conversation: Conversation, _ index: Int) -> String? {
        let turns = conversation.turns
        let when = { (i: Int) in ChatTime.when(turns[i], last: i == turns.count - 1, updatedAt: conversation.updatedAt) }
        guard let date = when(index) else { return nil }
        if index > 0, let before = when(index - 1), Calendar.current.isDate(before, inSameDayAs: date) { return nil }
        return ChatTime.day(date)
    }

    // Scrolls a just opened chat to its latest turn (twice: the lazy list knows far turns only by estimate),
    // then lets scrolling to the top add earlier turns.
    private func openAtLatestTurn(_ proxy: ScrollViewProxy) {
        let chat = discussion.currentID
        // Opened from a search result: show that turn instead.
        if discussion.navigation.jumpTurn != nil { return scrollToJump(proxy, opening: true) }
        DispatchQueue.main.async {
            if let last = discussion.current.turns.last { proxy.scrollTo(last.id, anchor: .top) }
            DispatchQueue.main.async {
                if discussion.currentID == chat, let last = discussion.current.turns.last { proxy.scrollTo(last.id, anchor: .top) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard discussion.currentID == chat else { return }
            discussion.navigation.reachedBottom = true
            // A short last page leaves the row in view already: no scroll would add the next one.
            if discussion.navigation.earlierRowInView { showEarlierTurns(proxy) }
        }
    }

    // Scrolls to the turn asked for (⌘F, a search result). Again after layout: far turns are known only by estimate.
    private func scrollToJump(_ proxy: ScrollViewProxy, opening: Bool = false) {
        guard let target = discussion.navigation.jumpTurn else { return }
        let chat = discussion.currentID
        for delay in [0.0, 0.05, 0.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if discussion.currentID == chat, discussion.navigation.jumpTurn == target {
                    if delay > 0, let location = discussion.navigation.replyTarget, location.turn == target {
                        if location.composing { proxy.scrollTo(ChatViewSize.bottomID, anchor: .bottom) }
                        else { proxy.scrollTo(location.key, anchor: .center) }
                    } else { proxy.scrollTo(target, anchor: .top) }
                }
            }
        }
        // Earlier pages load only after the user scrolls up from here.
        if opening { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if discussion.currentID == chat { discussion.navigation.reachedBottom = true } } }
    }

    // Adds the next page of earlier turns and keeps the turn being read where it was.
    private func showEarlierTurns(_ proxy: ScrollViewProxy) {
        let turns = discussion.current.turns
        guard !discussion.navigation.loadingEarlier, turns.count > discussion.navigation.shownTurns else { return }
        discussion.navigation.loadingEarlier = true
        let anchor = turns[turns.count - discussion.navigation.shownTurns].id
        discussion.navigation.shownTurns += ChatNavigation.turnPage
        DispatchQueue.main.async {
            proxy.scrollTo(anchor, anchor: .top)
            DispatchQueue.main.async { discussion.navigation.loadingEarlier = false }
        }
    }
}

private struct TranscriptTopKey: PreferenceKey {
    static var defaultValue: CGFloat = -.infinity
    // Only the "show earlier" row sets it; the larger value keeps it from being overwritten by the views after it.
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct TranscriptBottomKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
