import Cocoa
import SwiftUI
import AIAccounts
import AIChatRecords
import AILocalization
import AIWorkspace
@testable import AIProjects
@testable import AIChat

private final class OffscreenKeyWindow: NSWindow { override var canBecomeKey: Bool { true } }

private struct TestPhotoOverlay: View {
    @ObservedObject var photo = PhotoViewer.shared
    var body: some View {
        if let image = photo.image {
            PhotoOverlay(item: image, editor: photo.editor, actions: nil) { photo.image = nil }
        }
    }
}

private func checkPictureReplyFocus() {
    let discussion = Discussion(model: AppModel(persist: false)), photo = PhotoViewer.shared
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 160, pixelsHigh: 160, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let png = bitmap.representation(using: .png, properties: [:])!
    let item = try! ImageStore.importImage(png, name: "picture-1.png", conversationID: discussion.currentID)
    var turn = ChatTurn(question: "Show picture", final: "Here is the picture.", finalBy: "Claude", mode: 0)
    turn.finalImages = [item]
    discussion.conversations[0].turns = [turn]
    var picture = CGRect.zero
    let answer = VStack {
        MarkdownText(text: turn.final!, size: 15)
        InlinePicture(item: item, maxSide: 120)
            .background(GeometryReader { g in Color.clear.onAppear { picture = g.frame(in: .global) } })
        ReplyButton()
    }.replyable(turn, "final", discussion)
    let host = NSHostingView(rootView: answer.frame(width: 480, height: 360).overlay { TestPhotoOverlay() })
    let window = OffscreenKeyWindow(contentRect: NSRect(x: -10000, y: -10000, width: 480, height: 360),
                                    styleMask: [.borderless], backing: .buffered, defer: false)
    window.alphaValue = 0
    window.contentView = host
    window.orderBack(nil)
    window.makeKey()
    defer { window.orderOut(nil); window.contentView = nil; photo.image = nil }

    func pump() {
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
    }
    func quote(in view: NSView) -> QuoteTextView? {
        if let text = view as? QuoteTextView { return text }
        return view.subviews.compactMap { quote(in: $0) }.first
    }
    func focus(_ view: NSView) {
        precondition(window.makeFirstResponder(view))
        pump()
        precondition(window.firstResponder === view, "answer did not take focus")
    }
    func pressReply() {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "R", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15)!
        _ = window.performKeyEquivalent(with: event)
        pump()
    }
    pump()
    // Resolve the answer before the viewer adds controls. Focus text directly, independent of font metrics.
    guard let text = quote(in: host), let first = host.nextValidKeyView,
          let container = first === text ? text.nextValidKeyView : first else { preconditionFailure("missing answer") }
    func checkReleased(_ step: String) {
        pump()
        precondition(window.firstResponder !== container && window.firstResponder !== text, "answer still focused after \(step)")
        pressReply()
        precondition(discussion.draftReply == nil, "⌘⇧R still targeted the answer after \(step)")
    }

    focus(container)
    precondition(!picture.isEmpty)
    let point = host.convert(NSPoint(x: picture.midX, y: picture.midY), to: nil)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!)
        pump()
    }
    precondition(photo.image?.id == item.id, "clicking the picture did not open it")
    checkReleased("opening the viewer")
    focus(container)
    photo.image = nil
    checkReleased("closing the viewer")

    for view in [container, text] {
        focus(view)
        FileTabs.openPicture(item, in: discussion)
        precondition(discussion.navigation.fileTabs.count == 1 && discussion.navigation.fileTabs[0].picture)
        checkReleased("opening or reusing the picture tab")
        focus(view)
        pressReply()
        precondition(discussion.draftReply?.turn == turn.id && discussion.draftReply?.part == "final", "intentional ⌘⇧R failed")
        discussion.draftReply = nil
    }

    // Ordinary file links share the same tab-opening path. Only images should clear reply focus.
    let folder = ChatFolders.folder(discussion.currentID)
    let note = folder.appendingPathComponent("note.txt"), image = folder.appendingPathComponent("linked.png")
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try! Data("note".utf8).write(to: note)
    try! png.write(to: image)
    focus(container)
    FileTabs.open(note.path, in: discussion)
    pump()
    precondition(window.firstResponder === container, "a non-image link cleared answer focus")
    FileTabs.open(image.path, in: discussion)
    checkReleased("opening an image link")
    discussion.closeTab(.file(discussion.navigation.fileTabs.last!))
    checkReleased("closing the image tab")
    print("PASS: viewing a picture releases answer focus and refocusing restores ⌘⇧R")
}

// Like ChatView, the parent redraws when the selection changes. Keep the same dock mounted.
private struct DockHost: View {
    @ObservedObject var discussion: Discussion
    var body: some View {
        if discussion.current.coordinatorOf != nil {
            OpenRoomDock(discussion: discussion, rooms: discussion.openRooms)
        }
    }
}

private func checkDockSwitch(_ folded: CGFloat) {
    let discussion = Discussion(model: AppModel()), rooms = discussion.openRooms
    func coordinator(_ name: String, copy: Bool) -> UUID {
        let project = ProjectBinding(root: "", common: "", remote: "", remoteURL: "", kind: "folderless", id: ProjectBinding.newID())
        var chat = Conversation(title: name, workspace: WorkspaceBinding(roots: [], project: project))
        chat.coordinatorOf = project.groupKey
        chat.turns = [ChatTurn(question: name)]
        discussion.conversations.append(chat)
        var first = RoomOrder(id: 1, room: UUID(), coordinator: chat.id, text: name, slots: [])
        first.state = .running
        var second = RoomOrder(id: 2, room: first.room, coordinator: chat.id, text: name + " follow-up", slots: [])
        if copy {
            second.state = .done
            second.runs = [.init(state: .done, branch: "copy/2")]
        } else { second.after = [1] }
        try! rooms.store(project.groupKey).update { $0.orders = [first, second] }
        return chat.id
    }
    let cats = coordinator("Cats", copy: true), app = coordinator("Illuminati", copy: false)
    discussion.open(cats)
    let host = NSHostingView(rootView: DockHost(discussion: discussion).frame(width: 700))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    func height() -> CGFloat {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        return host.fittingSize.height
    }
    let withCopy = height()
    precondition(withCopy > folded)
    precondition(rooms.shownActivity.coordinators[cats]?.orders == 1 && rooms.shownActivity.coordinators[app]?.orders == 2)
    discussion.open(app)
    let withoutCopy = height()
    precondition(withoutCopy == folded, "previous project's copy review stayed in the dock: \(withoutCopy) vs \(folded)")
    OrderDockFold.shared.toggle(app)
    defer { OrderDockFold.shared.toggle(app) }
    let twoRows = height()
    precondition(twoRows > withCopy)
    discussion.open(cats)
    precondition(height() == withCopy, "switching back should restore the folded dock and copy review")
    discussion.open(app)
    precondition(height() == twoRows, "the new chat should show its two expanded orders immediately")
    print("PASS: switching coordinators refreshes orders and copy review independently of order changes")
}

// Resizing the chat pane (window or Notes width) re-wraps every reply. The answer's text view once kept the height
// of the width it was first measured at, and its text bled over the footer and the next turns; some stayed wrong
// after the pane was widened again. Wide → narrow → wide: each reply's text must fit its frame, wrap at the frame's
// width, not overlap the next text, and come back to its first height.
private func checkTranscriptResize() {
    let model = AppModel(persist: false), discussion = Discussion(model: model)
    let png = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 120, pixelsHigh: 90, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        .representation(using: .png, properties: [:])!
    let room = discussion.currentID
    let paragraph = "This reply is long enough to wrap onto several lines when the chat pane gets narrow, with **bold**, `code` and a [link](https://example.com) so the Markdown path draws it."
    discussion.conversations[0].turns = (0..<4).map { n in
        var turn = ChatTurn(question: "Question \(n): " + String(repeating: "please look at this ", count: 6), mode: 0)
        turn.modeVersion = 2
        turn.final = "## Result \(n)\n\n" + Array(repeating: paragraph, count: 3).joined(separator: "\n\n") + "\n\n- item one that is also fairly long to wrap\n- item two"
        turn.finalBy = "Claude"
        turn.answeredAt = Date()
        if n % 2 == 1 {
            turn.images = (0..<2).map { try! ImageStore.importImage(png, name: "shot-\($0).png", conversationID: room) }
            turn.workspaceChanges = [WorkspaceChange(path: "/tmp/a.swift", kind: "modified"), WorkspaceChange(path: "/tmp/b.swift", kind: "added")]
        }
        return turn
    }
    SidebarPin.shared.peek = false; SidebarPin.shared.pinned = true
    let window = ChatDragWindow(contentViewController: NSHostingController(rootView: ChatView(discussion: discussion, model: model)))
    defer { window.contentView = nil }
    func pump() { window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    func texts(_ view: NSView) -> [QuoteTextView] { (view as? QuoteTextView).map { [$0] } ?? view.subviews.flatMap(texts) }
    // Per reply text, top to bottom: its frame in the window and the height its text needs at that frame's width.
    func measure(_ step: String) -> [(id: ObjectIdentifier, frame: CGRect)] {
        for _ in 0..<15 { pump() }
        let found = texts(window.contentView!).filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor && $0.frame.width > 1 }
        precondition(found.count >= 8, "\(step): only \(found.count) reply texts on screen")
        let rows = found.map { text -> (id: ObjectIdentifier, frame: CGRect) in
            let frame = text.convert(text.bounds, to: nil), container = text.textContainer!, layout = text.layoutManager!
            precondition(abs(container.containerSize.width - text.bounds.width) < 1,
                         "\(step): text wraps at \(container.containerSize.width) in a \(text.bounds.width) wide frame")
            layout.ensureLayout(for: container)
            let needed = ceil(layout.usedRect(for: container).height)
            precondition(abs(needed - text.bounds.height) <= 1, "\(step): text needs \(needed) in a \(text.bounds.height) high frame")
            return (ObjectIdentifier(text), frame)
        }.sorted { $0.frame.maxY > $1.frame.maxY }
        for (a, b) in zip(rows, rows.dropFirst()) where a.frame.minX < b.frame.maxX && b.frame.minX < a.frame.maxX {
            precondition(b.frame.maxY <= a.frame.minY + 0.5, "\(step): reply texts overlap (\(a.frame) over \(b.frame))")
        }
        return rows
    }
    window.setContentSize(NSSize(width: 1320, height: 2400))
    let wide = measure("wide")
    window.setContentSize(NSSize(width: 560, height: 2400))
    let narrow = measure("narrow")
    precondition(narrow.map(\.frame.height).reduce(0, +) > wide.map(\.frame.height).reduce(0, +) + 100, "narrow replies did not grow")
    window.setContentSize(NSSize(width: 1320, height: 2400))
    let back = Dictionary(measure("wide again").map { ($0.id, $0.frame.height) }, uniquingKeysWith: { a, _ in a })
    for row in wide { if let height = back[row.id] { precondition(abs(height - row.frame.height) <= 1, "a reply stayed \(height) high after widening, was \(row.frame.height)") } }
    print("PASS: replies re-wrap on a narrow chat pane and come back when it widens (\(wide.count) texts, \(Int(wide.map(\.frame.height).reduce(0, +))) → \(Int(narrow.map(\.frame.height).reduce(0, +)))pt)")
}

// Screens that hold still must not redraw themselves. A TODO report card once set its @Published flag on every
// redraw (the same value), which redrew it again: the app sat at 100% CPU and stopped answering (2026-11-14).
// Hosted for 2 seconds with nothing changing, a card must use almost no CPU; with the loop the run loop never
// returned, so the stage's time limit catches that too.
@main struct ScreensIdle { static func main() {
    let list = UUID(), other = UUID()
    var ordered: [TodoItem] = []
    for n in 0..<25 {
        var item = TodoItem(listID: list, title: "Finished \(n)")
        item.state = n % 2 == 0 ? .done : .cancelled
        item.updatedAt = Date(timeIntervalSince1970: Double(n))
        item.finishedAt = n == 24 ? nil : item.updatedAt
        ordered.append(item)
    }
    // A newer edit must not override an existing completion time.
    ordered[0].updatedAt = Date(timeIntervalSince1970: 1000)
    let active = [TodoItem.State.draft, .ready, .running, .review, .needsYou].map { state -> TodoItem in
        var item = TodoItem(listID: list, title: "Active"); item.state = state; return item
    }
    ordered.insert(contentsOf: active, at: 12)
    func check(_ limit: Int, count: Int, hidden: Int) {
        let shown = TodoDraft.shownRows(ordered, showDone: true, doneLimit: limit)
        let expected = ordered.filter { active.map(\.id).contains($0.id) || ($0.finishedAt ?? $0.updatedAt) >= Date(timeIntervalSince1970: Double(25 - count)) && $0.id != ordered[0].id }
        precondition(shown.rows.map(\.id) == expected.map(\.id) && shown.hiddenDone == hidden)
    }
    check(10, count: 10, hidden: 15)
    check(20, count: 20, hidden: 5)
    let all = TodoDraft.shownRows(ordered, showDone: true, doneLimit: 30)
    precondition(all.rows.map(\.id) == ordered.map(\.id) && all.hiddenDone == 0)
    precondition(TodoDraft.shownRows(ordered, showDone: false, doneLimit: 30).rows.map(\.id) == active.map(\.id))
    precondition(TodoDraft.shownRows([], showDone: true, doneLimit: 10).hiddenDone == 0)
    let tied = Array(ordered.prefix(2)).map { item -> TodoItem in
        var copy = item; copy.finishedAt = Date(timeIntervalSince1970: 1); return copy
    }
    precondition(TodoDraft.shownRows(tied, showDone: true, doneLimit: 1).rows.first?.id == tied.first?.id)
    let draft = TodoDraft()
    draft.showDone = true; draft.showMoreDone(list); draft.showMoreDone(list)
    precondition(draft.doneLimit(list) == 30 && draft.doneLimit(other) == 10)
    draft.showLessDone(list); precondition(draft.doneLimit(list) == 10)
    draft.showMoreDone(list); draft.showDone = false; draft.showDone = true
    precondition(draft.doneLimits.isEmpty && draft.doneLimit(list) == 10)
    print("PASS: TODO finished rows page by recency and preserve board order")
    for item in active {
        let initial = item.state == .review || item.state == .needsYou
        precondition(draft.showsGoal(item) == initial)
        draft.toggleGoal(item)
        precondition(draft.showsGoal(item) != initial && !draft.resultsOpen.contains(item.id))
        var next = item
        next.state = .running
        if initial { precondition(!draft.showsGoal(next)) }
        next.state = .review; next.stateSince = Date()
        precondition(draft.showsGoal(next))
        draft.toggleGoal(item)
        precondition(draft.showsGoal(item) == initial)
    }
    print("PASS: TODO checklist defaults and toggles independently of the result")
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    // Use the real parser with an in-memory fixture. No project or user data is needed.
    func checkDiffPanel() {
        let records = [":100644 100644 1111111 2222222 M", "file.swift",
                       ":000000 100644 0000000 3333333 A", "large", "2\t2\tfile.swift", "5000\t0\tlarge", "", ""]
        let patch = """
        diff --git a/file.swift b/file.swift
        @@ -1,2 +1,2 @@
         unchanged
        -before
        +after
        @@ -55 +55 @@
        -old
        +new
        diff --git a/large b/large
        @@ -0,0 +1,5000 @@

        """ + String(repeating: "+another line\n", count: 5000)
        let parser = ReviewDiffParser()
        parser.consume(Data((records.joined(separator: "\0") + patch).utf8))
        let fixture = try! parser.finish()
        func target(_ source: DiffSource) -> DiffTarget { DiffTarget(root: "", source: source) }
        let sources: [DiffSource] = [.turn(start: "a"), .turn(start: "a", end: "b"), .twoTurns("a", "b"),
                                     .orderRun(base: "a"), .subRoom(base: "a", branch: "copy/1"),
                                     .workingTree, .commit("0123456789"), .range("a", "b")]
        precondition(Set(sources.map { target($0).title }).count == sources.count)
        precondition(target(sources[4]).title.contains("copy/1") && target(sources[6]).title.hasSuffix("012345678"))
        let model = DiffPanelModel(target(sources[2]), fixture: fixture)
        precondition(model.file?.path == "file.swift" && model.rows.count == 8)
        guard case .gap(old: 3, new: 3, count: 52) = model.rows[4] else { fatalError("Missing folded context") }
        model.select(5)
        precondition(model.selection == 0)
        model.select(1)
        precondition(model.file?.path == "large" && model.hasMore && model.rows.count == DiffPanelModel.page + 1)
        model.more()
        precondition(model.rows.count == DiffPanelModel.page * 2 + 1)
        for _ in 2..<20 { model.more() }
        precondition(!model.hasMore && model.rows.count == 5001)
        model.select(0)
        precondition(model.rows.count == 8 && !model.hasMore)
        let old = ReviewSelection(rows: model.rows, side: .old, from: 1, to: 2)!
        let new = ReviewSelection(rows: model.rows, side: .new, from: 3, to: 1)!
        precondition(old.lines == 1...2 && old.excerpt == "unchanged\nbefore")
        precondition(new.lines == 1...2 && new.excerpt == "unchanged\nafter")
        precondition(ReviewSelection(rows: model.rows, side: .new, from: 3, to: 7) == nil)
        precondition(ReviewSelection(rows: model.rows, side: .new, from: 2, to: 2) == nil)
        let first = ReviewNote(diff: model.target, path: "file.swift", side: new.side, lines: new.lines,
                               excerpt: new.excerpt, body: "first", target: .chat)
        let later = ReviewNote(diff: model.target, path: "file.swift", side: .old, lines: 55...55,
                               excerpt: "old", body: "second", target: .chat)
        let ticks = String(repeating: "\u{60}", count: 3)
        let other = ReviewNote(diff: model.target, path: "large", side: .new, lines: 1...3,
                               excerpt: "    @AI\n\(ticks)\n", body: "last", target: .chat)
        let notes = [other, later, first]
        let message = ReviewNote.message(notes)
        let fence = ticks + "\u{60}"
        precondition(message == "file.swift · new L1–L2\n\(ticks)\nunchanged\nafter\n\(ticks)\nfirst\n\n" +
                     "file.swift · old L55–L55\n\(ticks)\nold\n\(ticks)\nsecond\n\n" +
                     "large · new L1–L3\n\(fence)\n    @AI\n\(ticks)\n\n\(fence)\nlast")
        let blank = ReviewNote(diff: model.target, path: "large", side: .new, lines: 1...1,
                               excerpt: "", body: "blank", target: .chat)
        precondition(ReviewNote.message([blank]).contains("\(ticks)\n\n\(ticks)"))
        let inline = model.inlineComments([first, later, blank])
        precondition(inline.count == 2 && inline[3] == [first] && inline[6] == [later])

        let d = Discussion(model: AppModel()), room = d.currentID
        for index in [0, 1, 2, 5, 6, 7] { precondition(target(sources[index]).destination(state: nil) == .chat) }
        var order = target(sources[3]), copy = target(sources[4])
        precondition(order.destination(state: .running) == nil && copy.destination(state: nil) == nil)
        order.order = DiffTarget.Order(coordinator: room, id: 4, run: UUID())
        copy.order = order.order
        for diff in [order, copy] {
            precondition(diff.destination(state: .running) == .order && diff.destination(state: nil) == nil)
            for state in [RoomOrder.State.done, .failed, .stopped] { precondition(diff.destination(state: state) == .coordinator) }
        }
        copy.order = nil
        copy.sub = SubRoomLink(room: room, split: "s", n: 2)
        precondition(copy.destination(state: nil) == .subRoom)
        var different = model.target
        different.turns = [UUID(), UUID()]
        precondition(!different.matches(model.target))

        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
        let legacy = try! decoder.decode(Conversation.self, from: encoder.encode(Conversation()))
        precondition(legacy.reviewNotes == nil)
        var chat = Conversation(id: room)
        chat.reviewNotes = notes.map { note in
            var note = note
            note.createdAt = Date(timeIntervalSince1970: 10)
            return note
        }
        chat.updateReviews([later.id]) { $0.sentAt = Date(timeIntervalSince1970: 42) }
        chat.updateReviews([first.id]) { $0.attached = true }
        let restored = try! decoder.decode(Conversation.self, from: encoder.encode(chat))
        precondition(restored.reviewNotes == chat.reviewNotes)
        precondition(restored.attachedReviews.map(\.id) == [first.id])
        d.conversations[0].reviewNotes = notes
        let delivery = ReviewDelivery(discussion: d, room: room, diff: model.target)
        d.draft = "typed"
        precondition(delivery.send(path: "large") == nil && d.current.attachedReviews.count == 1)
        precondition(d.draft == "typed" && d.current.attachedReviews.first?.id == other.id)
        precondition(delivery.send(path: nil) == nil && d.current.attachedReviews.count == 3)
        precondition(delivery.send(path: nil) == nil && d.current.attachedReviews.count == 3, "do not attach twice")
        var queued = QueuedMessage.review(message)
        queued.text = "typed"
        let ready = d.prepare(queued, room: room)
        precondition(ready.question == "typed\n\n" + message && ready.mentioned.isEmpty)
        // A busy chat with no steering channel queues the chip. Editing restores its notes.
        d.running = true
        d.send()
        let sent = d.current.queued!.first!
        precondition(d.current.attachedReviews.isEmpty && d.current.reviewNotes!.allSatisfy { $0.sentAt != nil })
        precondition(d.prepare(sent, room: room).question == ready.question)
        d.editQueued(sent.id)
        d.running = false
        precondition(d.current.attachedReviews.count == 3 && d.draft == "typed" && d.current.queued == nil)
        let host = NSHostingView(rootView: DiffPanel(model: model, discussion: d).frame(width: 680, height: 480))
        host.frame = NSRect(x: 0, y: 0, width: 680, height: 480)
        host.layoutSubtreeIfNeeded()
        precondition(host.fittingSize.width == 680 && host.fittingSize.height == 480)
        print("PASS: Diff panel selection, 5,000-line paging, context folds, source titles and fixture layout")
    }
    checkDiffPanel()
    func cpu() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6 }
    let discussion = Discussion(model: AppModel())
    for (state, withGoal) in [(TodoItem.State.review, false), (.needsYou, false), (.review, true), (.needsYou, true)] {
        var item = TodoItem(listID: UUID(), title: "Check")
        item.state = state
        item.result = "Done"
        if withGoal {
            var lines = (1...12).map { TodoGoalSnapshot.Line(id: $0, text: "Check", state: "done", evidence: "commit 4d0d467") }
            if state == .needsYou { lines.append(.init(id: 13, text: "Access", state: "blocked", reason: "Grant access")) }
            item.goal = TodoGoalSnapshot(total: lines.count, done: 12, lines: lines, moved: true)
        }
        let host = NSHostingView(rootView: TodoCard(item: item, discussion: discussion).frame(width: 700, height: 300))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        for _ in 0..<5 { host.layoutSubtreeIfNeeded(); window.displayIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let start = cpu()
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        let used = cpu() - start
        guard used < 0.5 else { print("FAIL: a TODO card (\(state)) redraws itself while nothing changes (\(used) s CPU in 2 s)"); exit(1) }
        window.contentView = nil
    }
    print("PASS: TODO cards stay still when nothing changes")

    // A coordinator chat's orders dock (OrderDockCard): one line folded; unfolded, 10 orders scroll inside about 35% of
    // the chat's height instead of being cut at 6, and the card holds still.
    let dockChat = UUID()
    let dockRows = (1...10).map { n in
        OrderDockRow(id: n, tag: "#\(n)", room: "R\(n)", roomTag: "R\(n)", roomTitle: "Room \(n)", title: "Room \(n) · STEP P\(n)", state: n <= 3 ? .running : .waiting,
                     who: n <= 3 ? "ChatGPT (개인)" : "", tool: n <= 3 ? "Bash" : nil, minutes: n <= 3 ? 100 + n : nil,
                     after: n <= 3 ? [] : [n - 1], afterTags: n <= 3 ? [] : ["#\(n - 1)"], prompt: String(repeating: "Order text \(n). ", count: 30))
    }
    ChatLayout.shared.measure(height: 720)
    func dockHeight() -> CGFloat {
        let host = NSHostingView(rootView: OrderDockCard(discussion: discussion, coordinator: dockChat, rows: dockRows, orders: []).frame(width: 700))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        for _ in 0..<5 { host.layoutSubtreeIfNeeded(); window.displayIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let start = cpu()
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        guard cpu() - start < 0.5 else { print("FAIL: the orders dock redraws itself while nothing changes"); exit(1) }
        defer { window.contentView = nil }
        return host.fittingSize.height
    }
    let folded = dockHeight()
    OrderDockFold.shared.toggle(dockChat)
    let unfolded = dockHeight(), most = ChatLayout.shared.ordersMost
    precondition(folded < 40, "folded: one line (\(folded))")
    precondition(most == 240 && unfolded >= most && unfolded < most + 60, "unfolded: scrolls inside \(most) (\(unfolded))")
    precondition(OrderDockRows.summary(dockRows) == L("지시 10 · 실행 3 · 대기 7", "Orders 10 · running 3 · waiting 7"))
    print("PASS: the orders dock folds to one line and scrolls 10 orders inside 35% of the chat")
    checkDockSwitch(folded)

    // Settings > Skills & Memory > Manage skills (SkillsWindow.swift): the window shows and holds still, its toggle and
    // turn-all buttons reach the stores, and a skill turned off leaves the [Skills] list the AIs get.
    let project = SkillProject(id: "/tmp/skills-window-project", name: "Demo")
    func saved(_ outcome: SkillOutcome) -> Bool { if case .saved = outcome { return true }; return false }
    precondition(saved(SkillStore.shared.save(name: "tidy-notes", description: "Tidy meeting notes", body: "Steps", by: .user)))
    precondition(saved(SkillStore.shared.setLocked("tidy-notes", true)))
    precondition(saved(SkillStore.shared.save(name: "ai-helper", description: "Added by an AI", body: "Steps", by: .ai)))
    precondition(saved(ProjectSkillStore.shared.save(name: "build-check", description: "Build first", body: "Steps", by: .meeting, project: project.id)))
    let skillsWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 580), styleMask: [.titled], backing: .buffered, defer: false)
    skillsWindow.contentView = NSHostingView(rootView: SkillsView(projects: { [project] }, close: {}).frame(width: 880, height: 580))
    func settle() { for _ in 0..<5 { skillsWindow.contentView?.layoutSubtreeIfNeeded(); skillsWindow.displayIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
    settle()
    let skillsStart = cpu()
    RunLoop.main.run(until: Date().addingTimeInterval(2))
    guard cpu() - skillsStart < 0.5 else { print("FAIL: the skills window redraws itself while nothing changes"); exit(1) }
    func enabled(_ filter: SkillsFilter) -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: SkillsCatalog.rows(filter, projects: [project]).map { ($0.skill.name, $0.skill.record.enabled) })
    }
    func listed() -> String { SkillLink.rule(project: project.id, question: "", local: false) }
    precondition(enabled(.all) == ["tidy-notes": true, "ai-helper": true, "build-check": true])
    precondition(Set(enabled(.global).keys) == ["tidy-notes", "ai-helper"] && Set(enabled(.project(project.id)).keys) == ["build-check"])
    let rows = SkillsCatalog.rows(.all, projects: [project])
    precondition(rows.first { $0.skill.name == "tidy-notes" }?.skill.record.userLocked == true)
    for filter in [SkillsFilter.all, .global, .project(project.id), .project("/tmp/gone")] {   // the window filters rows in memory
        precondition(rows.filter { SkillsCatalog.shows($0, filter) }.map(\.id) == SkillsCatalog.rows(filter, projects: [project]).map(\.id))
    }
    precondition(rows.first { $0.skill.name == "build-check" }?.project == project)
    precondition(SkillsCatalog.set(rows.first { $0.skill.name == "tidy-notes" }!, false) == nil)
    precondition(enabled(.all) == ["tidy-notes": false, "ai-helper": true, "build-check": true])
    precondition(!listed().contains("tidy-notes") && listed().contains("ai-helper") && listed().contains("build-check"))
    precondition(SkillsCatalog.setAll(false, filter: .project(project.id), projects: [project]) == nil)
    precondition(enabled(.all) == ["tidy-notes": false, "ai-helper": true, "build-check": false])
    precondition(SkillsCatalog.setAll(true, filter: .all, projects: [project]) == nil)
    precondition(enabled(.all).values.allSatisfy { $0 })
    precondition(SkillsCatalog.setAll(false, filter: .global, projects: [project]) == nil)
    precondition(enabled(.all) == ["tidy-notes": false, "ai-helper": false, "build-check": true])
    precondition(!listed().contains("ai-helper") && listed().contains("build-check"))
    settle()   // the window redraws with the stores' changes
    print("PASS: the skills window shows every skill, and its toggles and turn-all buttons reach the stores")

    // The detail pane: opening a skill clears its "new" badge (lock unchanged) and holds still; saving there keeps the
    // lock as it was, [🔒 Lock] makes an AI need approval; delete keeps a tombstone and [Undo] brings that delete back.
    func globalRow(_ name: String) -> SkillRowItem? { SkillsCatalog.rows(.global, projects: [project]).first { $0.skill.name == name } }
    let aiID = globalRow("ai-helper")!.skill.record.id
    precondition(globalRow("ai-helper")!.skill.record.isNew && !globalRow("ai-helper")!.skill.record.userLocked)
    skillsWindow.contentView = NSHostingView(rootView: SkillsView(projects: { [project] }, close: {}, selected: globalRow("ai-helper")!.id).frame(width: 880, height: 580))
    settle()
    precondition(!globalRow("ai-helper")!.skill.record.isNew && !globalRow("ai-helper")!.skill.record.userLocked)
    let detailStart = cpu()
    RunLoop.main.run(until: Date().addingTimeInterval(2))
    guard cpu() - detailStart < 0.5 else { print("FAIL: the skills window with a skill open redraws itself while nothing changes"); exit(1) }
    // A change made after the editor opened is noticed before saving over it.
    let opened = SkillsCatalog.detail(globalRow("ai-helper")!)!
    precondition(SkillsCatalog.changed(globalRow("ai-helper")!, since: opened) == nil)
    if case .saved = SkillStore.shared.save(name: "ai-helper", description: opened.document.description, body: "AI's newer steps", by: .ai) {} else { preconditionFailure("the AI's edit") }
    precondition(SkillsCatalog.changed(globalRow("ai-helper")!, since: opened)?.document.body == "AI's newer steps")
    precondition(SkillsCatalog.save(globalRow("ai-helper")!, name: "ai-helper", description: "Edited by me", body: "New steps") == nil)
    let edited = globalRow("ai-helper")!
    precondition(!edited.skill.record.userLocked && edited.skill.record.id == aiID && edited.skill.record.createdBy == .ai
                 && SkillsCatalog.detail(edited)?.document.body == "New steps" && SkillsCatalog.changes(edited).first?.action == .add
                 && SkillsCatalog.changes(edited).last?.action == .update)
    let historyBeforeLock = SkillsCatalog.changes(edited).count
    precondition(SkillsCatalog.setLocked(edited, true) == nil && globalRow("ai-helper")!.skill.record.userLocked
                 && SkillsCatalog.changes(globalRow("ai-helper")!).count == historyBeforeLock)
    settle()   // the pane redraws with [🔓 Unlock]
    if case .needsApproval = SkillStore.shared.save(name: "ai-helper", description: "AI again", body: "x", by: .ai) {} else { preconditionFailure("an AI changed a skill the user locked") }
    // A SKILL.md put in by hand is locked; renaming it moves its folder instead of leaving a copy.
    let outside = SkillStore.folder.appendingPathComponent("outside-note", isDirectory: true)
    try! FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    try! SkillDocument.render(name: "outside-note", description: "By hand", body: "Hand steps").write(to: outside.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
    precondition(globalRow("outside-note")!.skill.externallyModified && globalRow("outside-note")!.skill.record.userLocked
                 && SkillsCatalog.setLocked(globalRow("outside-note")!, false) != nil)
    // A rename onto a name in use is refused before anything is written: the hand-made file keeps its text.
    precondition(SkillsCatalog.save(globalRow("outside-note")!, name: "tidy-notes", description: "Changed", body: "Changed steps") != nil
                 && SkillsCatalog.detail(globalRow("outside-note")!)?.document.body == "Hand steps"
                 && SkillsCatalog.detail(globalRow("tidy-notes")!)?.document.body != "Changed steps")
    precondition(SkillsCatalog.save(globalRow("outside-note")!, name: "outside-renamed", description: "By hand", body: "Hand steps") == nil)
    precondition(globalRow("outside-note") == nil && !FileManager.default.fileExists(atPath: outside.path)
                 && SkillsCatalog.detail(globalRow("outside-renamed")!)?.document.body == "Hand steps")
    settle()
    let removal = SkillsCatalog.delete(edited)
    precondition(removal.error == nil && removal.removed?.name == "ai-helper" && globalRow("ai-helper") == nil
                 && SkillStore.shared.tombstones().contains { $0.id == aiID } && !listed().contains("ai-helper"))
    precondition(SkillsCatalog.set(globalRow("tidy-notes")!, true) == nil)   // a later change to another skill does not get in the way
    precondition(SkillsCatalog.undo(removal.removed!) == nil)
    let restored = globalRow("ai-helper")!
    precondition(restored.skill.record.id == aiID && restored.skill.record.userLocked && SkillsCatalog.detail(restored)?.document.body == "New steps"
                 && !SkillStore.shared.tombstones().contains { $0.id == aiID } && globalRow("tidy-notes")!.skill.record.enabled)
    precondition(SkillsCatalog.undo(removal.removed!) != nil)   // that delete is already undone
    let normalRec = KnowledgeReviewRecord(id: UUID(), at: Date(), attendees: ["Claude", "ChatGPT"], candidates: [], partial: false)
    let partialRec = KnowledgeReviewRecord(id: UUID(), at: Date(), attendees: ["Claude", "Gemma"], candidates: [], partial: true)
    let normalSummary = SkillsCatalog.reviewSummary(normalRec)
    let partialSummary = SkillsCatalog.reviewSummary(partialRec)
    precondition(!normalSummary.contains("부분 검토") && !normalSummary.contains("Partial review")
                 && (partialSummary.contains("부분 검토") || partialSummary.contains("Partial review")))
    settle()
    skillsWindow.contentView = nil
    print("PASS: the skills window opens a skill (clears new), saves it as the user's (locked), and deletes it with Undo")
    // A streamed answer redraws the chat window on every piece but not its sidebar (ChatSidebar is Equatable; without it
    // the sidebar's body ran once per piece, docs/aichat-split-measure.md "사이드바 다시 그리기").
    let streamingModel = AppModel(persist: false)
    let streaming = Discussion(model: streamingModel)
    var answered = ChatTurn(question: "Earlier"); answered.final = "Answer"
    streaming.conversations = [Conversation(title: "Streaming", turns: [answered])]
    let room = streaming.conversations[0].id
    streaming.currentID = room
    SidebarPin.shared.peek = false; SidebarPin.shared.pinned = true
    let chatWindow = ChatDragWindow(contentViewController: NSHostingController(rootView: ChatView(discussion: streaming, model: streamingModel)))
    chatWindow.setContentSize(NSSize(width: 1320, height: 720))   // the sidebar beside the chat and Notes (PanelLayout: from 1112pt)
    func pump() { chatWindow.contentView?.layoutSubtreeIfNeeded(); chatWindow.displayIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    for _ in 0..<20 { pump() }
    let views = SidebarCount.chatView, bodies = SidebarCount.body
    streaming.change(room, save: true) { $0.turns.append(ChatTurn(question: "Long answer")) }
    streaming.runningRooms.insert(room)
    for _ in 0..<5 { pump() }
    precondition(SidebarCount.body > bodies, "the sidebar did not redraw when the answer started")
    for piece in 0..<40 {
        streaming.changeWriting(room, 1) { $0.partial = String(repeating: "word ", count: piece + 1); $0.partialBy = "Claude (School)" }
        pump()
    }
    let bodiesBeforeEnd = SidebarCount.body
    streaming.runningRooms.remove(room)
    for _ in 0..<20 { pump() }
    precondition(SidebarCount.body > bodiesBeforeEnd, "the sidebar did not redraw when the answer ended")
    precondition(SidebarCount.chatView - views >= 30, "the chat window redraws while the answer streams: \(SidebarCount.chatView - views)")
    precondition(SidebarCount.body - bodies <= 5, "the sidebar redrew \(SidebarCount.body - bodies) times for 40 pieces")
    chatWindow.contentView = nil
    print("PASS: a streamed answer redraws the chat window, not its sidebar (\(SidebarCount.body - bodies) of \(SidebarCount.chatView - views))")
    checkPictureReplyFocus()
    checkTranscriptResize()
}}
