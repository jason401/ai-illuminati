import SwiftUI
import AILocalization

// ⌘F moves by turn, with a separate stop for each matching answer hidden behind a summary.
enum ChatFind {
    struct Hit {
        let turn: UUID
        let count: Int
        var speaker: String? = nil
    }

    struct DigestMatches {
        let answers: [Hit]
        let panelAvailable: Bool
        var expand: Bool { !panelAvailable && !answers.isEmpty }

        // Return moves backwards. Visit the question/summary first, then the tabs in display order.
        func hits(turn: UUID, totalCount: Int) -> [Hit] {
            var hits = panelAvailable ? Array(answers.reversed()) : []
            // Keep matches from older replies without a resolvable tab in the turn's count.
            let count = totalCount - hits.reduce(0) { $0 + $1.count }
            if count > 0 { hits.append(Hit(turn: turn, count: count)) }
            return hits
        }
    }

    static func digestMatches(_ turn: ChatTurn, order: [String], words: String, panelAvailable: Bool) -> DigestMatches {
        var seen = Set<String>()   // PanelAnswer resolves a repeated name to its first column.
        let answers: [Hit] = words.isEmpty ? [] : turn.columns(order).compactMap { column in
            guard seen.insert(column.name).inserted, column.done, !column.failed, let text = column.text else { return nil }
            let count = ranges(text, words).count
            return count > 0 ? Hit(turn: turn.id, count: count, speaker: column.name) : nil
        }
        return DigestMatches(answers: answers, panelAvailable: panelAvailable)
    }

    static func ranges(_ text: String, _ query: String) -> [Range<String.Index>] {
        guard !query.isEmpty else { return [] }
        var found: [Range<String.Index>] = []
        var start = text.startIndex
        while let range = text.range(of: query, options: [.caseInsensitive], range: start..<text.endIndex) {
            found.append(range)
            start = range.upperBound
        }
        return found
    }

    static func hits(_ conversation: Conversation, _ query: String, panelAvailable: Bool = true) -> [Hit] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return [] }
        return conversation.turns.flatMap { turn -> [Hit] in
            let body = ranges(turn.question, words).count + ranges(turn.digest ?? "", words).count
            let count = (turn.moreAnswers ?? []).filter { !$0.failed }.reduce(body + ranges(turn.final ?? "", words).count) {
                $0 + ranges($1.text, words).count
            }
            guard count > 0 else { return [] }
            if turn.mode == 0, turn.digest != nil, let order = turn.answerOrder, order.count > 1 {
                return digestMatches(turn, order: order, words: words, panelAvailable: panelAvailable)
                    .hits(turn: turn.id, totalCount: count)
            }
            return [Hit(turn: turn.id, count: count)]
        }
    }

    // A paragraph or a code block can be taller than the panel. Approximate the vertical
    // position within it by the fraction of the text preceding the first match.
    static func firstBlock(_ text: String, _ query: String) -> (index: Int, fraction: CGFloat)? {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return nil }
        for (index, block) in ChatMarkdown.cachedBlocks(text).enumerated() {
            let body: String
            switch block {
            case .text(let value), .heading(_, let value), .code(_, _, let value, _): body = value
            case .table(let header, let rows): body = (header + rows.flatMap { $0 }).joined(separator: "\n")
            default: continue
            }
            if let range = body.range(of: words, options: .caseInsensitive) {
                return (index, CGFloat(body.distance(from: body.startIndex, to: range.lowerBound)) / CGFloat(body.count))
            }
        }
        return nil
    }

    // Marks the words in a drawn piece of text (the turn being shown in a stronger color).
    static func highlighted(_ text: AttributedString, _ query: String, current: Bool) -> AttributedString {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return text }
        var result = text
        let plain = String(text.characters)
        for range in ranges(plain, words) {
            let lower = plain.distance(from: plain.startIndex, to: range.lowerBound)
            let length = plain.distance(from: range.lowerBound, to: range.upperBound)
            let start = result.index(result.startIndex, offsetByCharacters: lower)
            let end = result.index(start, offsetByCharacters: length)
            result[start..<end].backgroundColor = current ? Color.orange.opacity(0.55) : Color.yellow.opacity(0.35)
        }
        return result
    }
}

// What the transcript highlights: the words, and whether this turn is the one moved to.
struct FindHighlight: Equatable {
    var words = ""
    var current = false
    func apply(_ text: AttributedString) -> AttributedString { words.isEmpty ? text : ChatFind.highlighted(text, words, current: current) }
}

extension Discussion {
    func line(_ reply: AnswerReply, in chat: Conversation) -> QuoteLine {
        guard reply.turn == nil, openRooms.original(reply, coordinator: chat.id) != nil else { return chat.quote(reply) }
        return QuoteLine(turn: nil, id: reply.key, title: reply.name, text: reply.preview)
    }

    func visit(_ line: QuoteLine, from: UUID?, part: String = "q") {
        guard let id = line.turn else { return }
        let origin = from ?? current.turns.last?.id ?? id
        navigation.replyBack = ReplyLocation(turn: origin, key: origin.uuidString + "." + part, composing: from == nil)
        locate(ReplyLocation(turn: id, key: line.id))
    }

    func locate(_ location: ReplyLocation) {
        navigation.replyTarget = location
        if let entry = location.key.split(separator: ".").last.flatMap({ UUID(uuidString: String($0)) }) {
            navigation.openEntries.insert(entry)
        }
        jump(to: location.turn, reply: true)
        if location.composing { navigation.focusRequest += 1 }
        let count = navigation.jumpCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) { [weak self] in
            if self?.navigation.jumpCount == count { self?.navigation.replyTarget = nil }
        }
    }

    func chooseReply(_ source: AnswerSource, selection: String?) {
        guard currentID == source.room else { return }
        guard let reply = source.reply(selection) else {
            attachmentError = L("인용할 문장을 800자 이내로 다시 선택해 주세요.", "Select up to 800 characters from this answer."); return
        }
        draftReply = reply
        navigation.focusRequest += 1
    }

    // Opens a chat at one of its messages (Project info's memory notes link to where they were written); false when
    // the chat is gone.
    @discardableResult public func openTurn(_ room: UUID, turn: UUID?) -> Bool {
        guard conversations.contains(where: { $0.id == room }) else { return false }
        open(room)
        if let turn { jump(to: turn) }
        return true
    }

    // Shows a turn of the open chat: draws enough earlier turns, then the transcript scrolls to it.
    func jump(to turn: UUID, reply: Bool = false) {
        if !reply { navigation.replyTarget = nil; navigation.replyBack = nil }
        guard let index = current.turns.firstIndex(where: { $0.id == turn }) else { return }
        navigation.shownTurns = max(navigation.shownTurns, current.turns.count - index)
        navigation.jumpTurn = turn
        navigation.jumpCount += 1
    }

    var findHits: [ChatFind.Hit] {
        ChatFind.hits(current, navigation.findText, panelAvailable: showingChat)
    }

    func findHighlight(turn: UUID, speaker: String? = nil) -> FindHighlight {
        guard navigation.findOpen else { return FindHighlight() }
        return FindHighlight(words: navigation.findText, current: navigation.jumpTurn == turn && navigation.findSpeaker == speaker)
    }

    // Merge or restore the tab stops without scrolling the transcript.
    func findPanelChanged() {
        guard navigation.findOpen, showingChat else { return }
        let hits = findHits
        guard let index = hits.lastIndex(where: { $0.turn == navigation.jumpTurn }) else { return }
        selectFindHit(hits[index], at: index, scroll: false)
    }

    // Re-locate by turn and speaker, even if earlier turns or the space for tabs changed.
    func findStep(_ delta: Int) {
        let hits = findHits
        guard !hits.isEmpty else { navigation.findPosition = 0; clearFindAnswer(); return }
        let at = hits.lastIndex { $0.turn == navigation.jumpTurn && $0.speaker == navigation.findSpeaker }
            ?? hits.lastIndex { $0.turn == navigation.jumpTurn }
        let index = (navigation.findFresh ? nil : at).map { ($0 + delta + hits.count) % hits.count } ?? (hits.count - 1)
        selectFindHit(hits[index], at: index)
    }

    func selectFindHit(_ hit: ChatFind.Hit, at index: Int, scroll: Bool = true) {
        navigation.findPosition = index
        navigation.findFresh = false
        if let speaker = hit.speaker {
            navigation.findSpeaker = speaker
            navigation.answersPanel = ChatNavigation.AnswersPanelTarget(turnID: hit.turn, speaker: speaker, openedByFind: navigation.answersPanel?.openedByFind ?? true)
        } else {
            clearFindAnswer()
        }
        if scroll { jump(to: hit.turn) }
    }

    private func clearFindAnswer() {
        navigation.findSpeaker = nil
        if navigation.answersPanel?.openedByFind == true { navigation.answersPanel = nil }
    }

    func closeFind() {
        clearFindAnswer()
        navigation.findOpen = false; navigation.findText = ""; navigation.findPosition = 0; navigation.findFresh = true
    }
}

// The bar above the transcript: the words, "2 / 5", earlier and next, close.
struct ChatFindBar: View {
    @ObservedObject var discussion: Discussion
    @FocusState private var focused: Bool

    var body: some View {
        let hits = discussion.findHits
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField(L("이 대화에서 찾기", "Find in this chat"), text: Binding(get: { discussion.navigation.findText }, set: { discussion.navigation.findText = $0 }))
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { discussion.findStep(-1) }
                .onExitCommand { discussion.closeFind() }
                .onChange(of: discussion.navigation.findText) { _ in discussion.navigation.findFresh = true; discussion.findStep(0) }
            if !discussion.navigation.findText.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(hits.isEmpty ? L("없음", "No results") : "\(discussion.navigation.findPosition + 1) / \(hits.count)")
                    .font(.system(size: 11)).foregroundColor(.secondary).monospacedDigit()
                    .help(L("찾은 말이 있는 턴과 답변 탭", "Matching turns and answer tabs"))
            }
            Button(action: { discussion.findStep(-1) }) { Image(systemName: "chevron.up").frame(width: 20, height: 20) }
                .buttonStyle(.plainHit).disabled(hits.isEmpty).help(L("이전 (Return)", "Previous (Return)"))
            Button(action: { discussion.findStep(1) }) { Image(systemName: "chevron.down").frame(width: 20, height: 20) }
                .buttonStyle(.plainHit).disabled(hits.isEmpty).help(L("다음", "Next"))
            Button(action: { discussion.closeFind() }) { Image(systemName: "xmark.circle.fill").frame(width: 20, height: 20) }
                .buttonStyle(.plainHit).foregroundColor(.secondary).help(L("닫기 (Esc)", "Close (Esc)"))
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .frame(maxWidth: 520)
        .onAppear { focused = true }
        .onChange(of: discussion.navigation.findFocus) { _ in focused = true }
    }
}
