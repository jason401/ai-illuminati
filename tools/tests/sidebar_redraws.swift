import Cocoa
import SwiftUI
import AIChatRecords
import AILocalization
import AIAccounts
@testable import AIChat

// Counts ChatSidebar redraws in an offscreen chat window (tools/tests/sidebar_redraws.sh, docs/aichat-split-measure.md):
// a fake answer streamed through Discussion.changeWriting, typing into the message box, the pointer over sidebar rows.
// Fixture chats live in memory under the test home; no AI is called and nothing is saved outside it.
@main struct SidebarRedraws {
    static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        ChatScreensApp.connect()
        AppLanguage.current = .english
        let count = Int(CommandLine.arguments.dropFirst().first ?? "") ?? 20
        let model = AppModel(persist: false)
        let chat = Discussion(model: model)
        let now = Date()
        chat.conversations = (0..<count).map { i in
            var turn = ChatTurn(question: "Question \(i)")
            turn.final = "Answer \(i)"; turn.finalBy = "Claude (School)"; turn.askedAt = now.addingTimeInterval(Double(-i * 600 - 30))
            return Conversation(title: "Chat \(i)", updatedAt: now.addingTimeInterval(Double(-i * 600)), turns: [turn], pinned: i % 30 == 29 ? true : nil)
        }
        let room = chat.conversations[0].id
        chat.currentID = room

        func reset() {
            SidebarCount.chatView = 0; SidebarCount.body = 0; SidebarCount.list = 0; SidebarCount.listNanos = 0; SidebarCount.summaryNanos = 0
            SidebarCount.summaries = 0; SidebarCount.changes = 0; SidebarCount.hovers = 0
        }
        func report(_ scenario: String, _ started: Date) {
            let ms = Date().timeIntervalSince(started) * 1000
            print("\(scenario) chats=\(count) seconds=\(String(format: "%.2f", ms / 1000)) \(SidebarCount.report)")
        }

        reset()
        var started = Date()
        let host = NSHostingController(rootView: ChatView(discussion: chat, model: model))
        host.sizingOptions = []
        let window = ChatDragWindow(contentViewController: host)
        ChatToolbar.style(window, discussion: chat)
        window.acceptsMouseMovedEvents = true
        SidebarPin.shared.peek = false
        SidebarPin.shared.pinned = true
        window.setContentSize(NSSize(width: 1320, height: 720))   // the sidebar beside the chat and Notes (PanelLayout: from 1112pt)
        func pump(_ seconds: TimeInterval = 0.01) {
            let end = Date().addingTimeInterval(seconds)
            repeat {
                host.view.layoutSubtreeIfNeeded(); window.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            } while Date() < end
        }
        // The window's first display, then a quiet second so nothing left over counts below.
        pump(1)
        report("open", started)

        // One answer of 200 pieces in the open chat: started, written piece by piece (saved every 2 s), finished.
        reset(); started = Date()
        let index = chat.conversations[0].turns.count
        chat.change(room, save: true) { c in
            var turn = ChatTurn(question: "Write a long answer"); turn.askedAt = Date(); turn.status = "Claude (School) answering…"
            c.turns.append(turn)
        }
        chat.runningRooms.insert(room)
        pump(0.05)
        var text = ""
        for piece in 0..<200 {
            text += "word\(piece) "
            let shown = text
            chat.changeWriting(room, index) { $0.partial = shown; $0.partialBy = "Claude (School)"; $0.lastActivityAt = Date() }
            pump(0.025)
        }
        chat.changeTurn(room, index, save: true) { t in
            t.final = text; t.finalBy = "Claude (School)"; t.partial = nil; t.partialBy = nil; t.status = ""; t.answeredAt = Date()
        }
        chat.runningRooms.remove(room)
        pump(0.5)
        report("stream200", started)

        // 50 characters typed into the message box, one at a time.
        reset(); started = Date()
        func editors(_ view: NSView) -> [NSTextView] { (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap(editors) }
        let box = editors(window.contentView!.superview ?? window.contentView!).first { $0.isEditable }
        if let box {
            window.makeFirstResponder(box)
            for letter in "Can you check the sidebar while this is typed, ok?" {
                box.insertText(String(letter), replacementRange: box.selectedRange()); pump(0.02)
            }
        }
        pump(0.3)
        print("typed draft=\(chat.draft.count) editor=\(box != nil)")
        precondition(chat.draft.count == 50, "the message box got \(chat.draft.count) of 50 letters")
        report("type50", started)

        // The pointer moved over 20 chat rows, one after another: what each row's onHover calls (exit, enter). An offscreen
        // window that is not key gets no pointer events, so the calls are made here.
        reset(); started = Date()
        let keys = chat.conversations.map(\.id.uuidString)
        func hover(_ key: String, _ inside: Bool) {
            #if SIDEBAR_BEFORE
            chat.hover(key, inside)
            #else
            SidebarCount.rowHover?.set(key, inside)
            #endif
        }
        for k in 0..<20 {
            hover(keys[k % keys.count], false); hover(keys[(k + 1) % keys.count], true)
            pump(0.05)
        }
        pump(0.3)
        precondition(SidebarCount.hovers == 39, "the rows' hover changed \(SidebarCount.hovers) of 39 times")
        report("hover20", started)
        // Same widths, text and notes toggles on both sides of the history cutoff.
        if ProcessInfo.processInfo.environment["AI_ILLUMINATI_RESIZE_SAMPLES"] == "1" {
            for turns in [2, 100] {
                let paragraph = String(repeating: "A sentence that wraps. 한글 문단도 다시 배치한다. ", count: 40)
                chat.change(room) { c in c.turns = (0..<turns).map { ChatTurn(question: "Question \($0)", final: paragraph) } }
                pump(0.2)
                let original = chat.draft
                for notes in [false, true] {
                    chat.showNotesPanel(notes, room: room)
                    pump(0.12)
                    var ms: [Double] = []
                    for width in [1320, 1250, 1180, 1110, 1040, 970, 900, 970, 1040, 1110, 1180, 1250, 1320] {
                        let begin = ProcessInfo.processInfo.systemUptime
                        window.setContentSize(NSSize(width: CGFloat(width), height: 720))
                        pump(0)
                        ms.append((ProcessInfo.processInfo.systemUptime - begin) * 1000)
                    }
                    precondition(chat.draft == original && chat.current.turns.count == turns)
                    print("resize chats=\(count) turns=\(turns) notes=\(notes) medianMS=\(ms.sorted()[6]) maxMS=\(ms.max()!)")
                }
            }
        }
        window.contentView = nil
    }
}
