import Foundation
import SwiftUI
import AILocalization
import AIRuntime
import AIWorkspace
import AIProjects

// A chat goal (끝까지 일하기, 2026-12-21): the checklist of what the user asked a project chat to finish. An answer alone does
// not end the work: while an item is still to do, the work loop sends the AI back (ProjectChat), another AI takes over when
// nothing moved, and after the turn the chat starts the next one by itself (time limit, usage reset, app restart: GoalRun).
// Saved with the chat (Conversation.goal). Items are locked once set (the AI cannot drop or reword them), `done` needs
// evidence, `skipped` needs the user's own words, `blocked` is for what only the user can do.
public struct ChatGoal: Codable, Equatable {
    public struct Item: Codable, Equatable, Identifiable {
        public enum State: String, Codable, CaseIterable { case todo, doing, done, blocked, skipped }
        public var id: Int
        public var text: String
        public var doneWhen: String?
        public var state: State
        public var evidence: String?     // done: the commit, test result or file that shows it
        public var reason: String?       // blocked: what the user must do; skipped: the user's words
        public var by: String?
        public var updatedAt: Date?
        // Set by the app, not the AI (the goal card's times): when it first became doing and when it was done, blocked or
        // skipped. Older chats: nil, no time shown.
        public var started: Date?
        public var ended: Date?
        // Who made the item: "todo" (the app, from the TODO's detail), "note:<epoch s>" (the app, from the user's change
        // request at that time), nil (the AI's goal_set/add). Older chats: nil.
        public var origin: String?
        public init(id: Int, text: String, doneWhen: String? = nil, state: State = .todo) {
            self.id = id; self.text = text; self.doneWhen = doneWhen; self.state = state
        }
        // Every state change goes through here so the times follow: open again (Go on, a new try) clears the end.
        mutating func move(to next: State, now: Date = Date()) {
            let was = state
            state = next
            switch next {
            case .doing: if started == nil { started = now }; ended = nil
            case .todo: ended = nil
            case .done, .blocked, .skipped: if was != next || ended == nil { ended = now }
            }
        }
    }
    public var id = UUID()
    public var title: String
    public var items: [Item]
    public var createdAt = Date()
    public var createdBy: String?
    public var finishedAt: Date?
    public var pausedBy: String?         // "user" (Stop or the goal card's button), "blocked" (only the user's items left), "error"
    public var pauseReason: String?
    public var stale: Int?               // goal checks in a row where nothing moved (the checklist, HEAD)
    public var resumeAt: Date?           // every AI out of usage: the next turn starts then
    public var turnMoved: Bool?          // the last turn moved the checklist or HEAD
    public var resumes: Int?             // turns the app started by itself (shown, never a limit)
    public var todoKey: String?          // the TODO that made it, "<TodoItem.id>#<piece or whole>"; nil: a chat goal
    public init(title: String, items: [Item], by: String? = nil) {
        self.title = title; self.items = items; self.createdBy = by
    }

    public var open: [Item] { items.filter { $0.state == .todo || $0.state == .doing } }
    public var blocked: [Item] { items.filter { $0.state == .blocked } }
    public var doneCount: Int { items.filter { $0.state == .done || $0.state == .skipped }.count }
    // Still to work on by the AIs: not finished, not paused, something open.
    public var active: Bool { finishedAt == nil && pausedBy == nil && !open.isEmpty }
    // Kept by the chat (a new goal_set may not replace it): working, paused or waiting for the user. Only ending it (✕) frees it.
    public var live: Bool { finishedAt == nil && (!open.isEmpty || !blocked.isEmpty) }

    // After a change: nothing open left ends it, or, with the user's items left, waits for the user.
    public mutating func settle(now: Date = Date()) {
        guard finishedAt == nil, open.isEmpty else { return }
        if blocked.isEmpty { finishedAt = now; pausedBy = nil; pauseReason = nil }
        else if pausedBy != "user" { pausedBy = "blocked"; pauseReason = nil }
    }

    // What moved counts as progress: the checklist's states and evidence, or a new commit. A changed diff alone does not.
    public func fingerprint(head: String?) -> String {
        items.map { "\($0.id):\($0.state.rawValue):\($0.evidence ?? "")" }.joined(separator: "|") + "#" + (head ?? "")
    }

    public var counts: String {
        L("\(doneCount)/\(items.count) 완료", "\(doneCount)/\(items.count) done") + (blocked.isEmpty ? "" : L(" · \(blocked.count)개 네 확인 필요", " · \(blocked.count) need you"))
    }

    // The checklist as the AI reads it in its prompt and tool results.
    public var listing: String {
        items.map { item in
            "#\(item.id) [\(item.state.rawValue)] \(item.text)" + (item.doneWhen.map { " (done when: \($0))" } ?? "")
                + (item.evidence.map { " — evidence: \($0)" } ?? "") + (item.reason.map { " — reason: \($0)" } ?? "")
        }.joined(separator: "\n")
    }

    // A turn's line (ChatTurn.goalNote): the items whose state moved since `start`, "#1 완료 · #2 진행 중". A goal made in this
    // turn (no start, or another goal) starts from nothing; an item not there before counts as todo.
    static func turnNote(from start: ChatGoal?, to goal: ChatGoal) -> String {
        let before = Dictionary((start?.id == goal.id ? start?.items ?? [] : []).map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        let moved = goal.items.filter { $0.state != (before[$0.id] ?? .todo) }.map { "#\($0.id) " + Self.word($0.state) }
        return moved.isEmpty ? L("변화 없음", "no change") : moved.joined(separator: " · ")
    }
    // One turn's line across goals: a goal finished and another set in the same turn keep the first one's line before it.
    // Called under GoalLink's lock (every save is), so one at a time.
    final class TurnLine {
        private var start: ChatGoal?, earlier: [String] = [], last: (id: UUID, line: String)?
        init(start: ChatGoal?) { self.start = start }
        func line(_ goal: ChatGoal) -> String {
            if let last, last.id != goal.id { earlier.append(last.line); start = nil }
            let line = ChatGoal.turnNote(from: start, to: goal)
            last = (goal.id, line)
            return (earlier + [line]).joined(separator: L(" · 새 Goal: ", " · new goal: "))
        }
    }
    static func word(_ state: Item.State) -> String {
        switch state {
        case .done: return L("완료", "done")
        case .doing: return L("진행 중", "in progress")
        case .blocked: return L("네가 할 일", "for you")
        case .skipped: return L("뺌", "dropped")
        case .todo: return L("할 일", "to do")
        }
    }

    static let maxItems = 40

    // goal_set's checklist: 1-40 items, each with its text (and what done means).
    static func parseItems(_ value: Any?, from first: Int = 1) -> [Item]? {
        guard let rows = value as? [[String: Any]], (1...maxItems).contains(rows.count) else { return nil }
        var items: [Item] = []
        for (k, row) in rows.enumerated() {
            let text = (row["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let when = (row["done_when"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            items.append(Item(id: first + k, text: String(text.prefix(300)), doneWhen: when.flatMap { $0.isEmpty ? nil : String($0.prefix(300)) }))
        }
        return items
    }

    // A TODO's checklist (TODO Goal 1/4), made by the app from its detail so the AI cannot start with a shorter plan: the
    // steps section's numbered lines at the line's start (indented and "-" lines under them are dropped: too long), then the
    // done section's list lines, marked as such. nil when neither section is there or both are empty (the AI's goal_set then).
    static let stepHeads = ["할 일", "할일", "steps", "what to do", "to do"]
    static let doneHeads = ["완료 기준", "완료 조건", "끝 조건", "done when", "definition of done"]
    static let otherHeads = ["정해진 결정", "결정 사항", "건드리지 말 것", "확인한 코드", "이미 있는 것", "참고", "목표와 이유"]

    static func todoItems(detail: String) -> [Item]? {
        var steps: [String] = [], dones: [String] = [], section = "", fenced = false
        for line in detail.components(separatedBy: .newlines) {
            let body = line.drop { $0.isWhitespace }
            if body.hasPrefix("```") { fenced.toggle(); continue }
            if fenced { continue }
            if let head = Self.head(line) {
                section = stepHeads.contains(head.key) ? "steps" : doneHeads.contains(head.key) ? "done" : ""
                if section == "done", !head.inline.isEmpty { dones.append(head.inline) }
            } else if section == "steps", let text = Self.numbered(Substring(line)) {
                steps.append(text)
            } else if section == "done", let text = Self.bullet(body) ?? Self.numbered(body) {
                dones.append(text)   // every check counts, sub-points too
            }
        }
        let texts = steps.map { String($0.prefix(300)) } + dones.map { String((L("완료 기준: ", "Done when: ") + $0).prefix(300)) }
        guard !texts.isEmpty else { return nil }
        return texts.prefix(maxItems).enumerated().map { k, text in
            var item = Item(id: k + 1, text: text)
            item.origin = "todo"
            return item
        }
    }
    // A section's head line, "## 완료 기준 (확인 방법):", "**Steps**", "할 일 — 구현", "Done when: swift test 통과" (inline: what
    // follows ":", kept as written). After the head word only a few words of its own, so "To do this, read X." is not one.
    private static func head(_ line: String) -> (key: String, inline: String)? {
        var t = line.drop { $0 == "#" || $0.isWhitespace }
        if t.hasPrefix("**") { t = t.dropFirst(2) }
        let lower = t.lowercased()
        guard let key = (stepHeads + doneHeads + otherHeads).first(where: { lower.hasPrefix($0) }) else { return nil }
        let marks = CharacterSet(charactersIn: "*").union(.whitespaces)
        var rest = t.dropFirst(key.count)
        let gap = rest.first
        rest = rest.drop { $0.isWhitespace || $0 == "*" }
        if rest.hasPrefix("("), let close = rest.firstIndex(of: ")") { rest = rest[rest.index(after: close)...] }
        let colon = rest.firstIndex { $0 == ":" || $0 == "：" }
        let words = (colon.map { rest[..<$0] } ?? rest).trimmingCharacters(in: marks)
        if !words.isEmpty {
            guard let gap, gap.isWhitespace || "—–-/·(".contains(gap), words.count <= 20,
                  !words.contains(where: { ".,;!?".contains($0) }), !words.hasSuffix("다"), !words.hasSuffix("요") else { return nil }
        }
        return (key, colon.map { rest[rest.index(after: $0)...].trimmingCharacters(in: marks) } ?? "")
    }
    // "1. text", "2) text", "3/ text" → text.
    private static func numbered(_ line: Substring) -> String? {
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard (1...3).contains(digits.count), let mark = line.dropFirst(digits.count).first, ".)/".contains(mark) else { return nil }
        let after = line.dropFirst(digits.count + 1)
        guard after.first?.isWhitespace ?? true else { return nil }
        let text = after.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }
    // "- text", "• text", "* text" → text.
    private static func bullet(_ line: Substring) -> String? {
        guard let mark = line.first, "-•*".contains(mark), line.dropFirst().first?.isWhitespace == true else { return nil }
        let text = line.dropFirst().trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    // The goal a TODO run starts with: a split's finish checks its own plan and done line (none saved: nil, not the whole TODO's
    // steps the pieces did), every other run its detail.
    static func forTodo(id: UUID, piece: String?, title: String, detail: String, finishDone: String?, finishDetail: String?) -> ChatGoal? {
        let source = piece == "finish" ? (finishDetail ?? "") + (finishDone.map { "\nDone when: " + $0 } ?? "") : detail
        guard let items = todoItems(detail: source) else { return nil }
        var goal = ChatGoal(title: String(title.prefix(120)), items: items, by: "app")
        goal.todoKey = id.uuidString + "#" + (piece ?? "whole")
        return goal
    }

    // The user's change requests on the TODO become items at the end, once each (by the note's time); a new one opens a finished
    // or paused goal again. Plain (time, text) pairs: TodoNote is AIProjects' type.
    static func noteItems(_ goal: ChatGoal, notes: [(at: Date, text: String)]) -> ChatGoal {
        var next = goal, added = false
        for note in notes {
            let origin = "note:\(Int(note.at.timeIntervalSince1970))"
            let line = note.text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first ?? ""
            guard !line.isEmpty, next.items.count < maxItems, !next.items.contains(where: { $0.origin == origin }) else { continue }
            var item = Item(id: (next.items.map(\.id).max() ?? 0) + 1, text: L("수정 요청: ", "Change request: ") + String(line.prefix(280)))
            item.origin = origin
            next.items.append(item)
            added = true
        }
        if added { next.finishedAt = nil; next.pausedBy = nil; next.pauseReason = nil }
        return next
    }

    // A TODO run's goal (TODO Goal 2/4): the saved one when this TODO (and piece) made it, so retries, restarts and answers keep
    // the checklist; otherwise a new one from its detail (nil: none there, the AI's goal_set). Then the user's own change requests
    // as items, and items blocked on the user open again when the user answered after the goal last changed (as Go on does).
    static func forTodoRun(saved: ChatGoal?, todo: TodoItem, now: Date = Date()) -> ChatGoal? {
        guard var goal = saved?.todoKey == todoKey(todo) ? saved : forTodo(id: todo.id, piece: todo.pieceName, title: todo.title, detail: todo.detail,
                                                                 finishDone: todo.finishPlan.done, finishDetail: todo.finishPlan.detail) else { return nil }
        let mine = todo.notes.filter { $0.by == nil }
        goal = noteItems(goal, notes: mine.filter { $0.kind == .feedback }.map { ($0.at, $0.text) })
        let changed = goal.items.compactMap(\.updatedAt).max() ?? goal.createdAt
        if goal.finishedAt == nil, mine.contains(where: { $0.kind == .answer && $0.at > changed }) {
            for i in goal.items.indices where goal.items[i].state == .blocked {
                goal.items[i].move(to: .todo, now: now); goal.items[i].reason = nil; goal.items[i].by = "app"; goal.items[i].updatedAt = now
            }
            if goal.pausedBy == "blocked" { goal.pausedBy = nil; goal.pauseReason = nil }
            goal.stale = 0
        }
        return goal
    }
    static func todoKey(_ todo: TodoItem) -> String { todo.id.uuidString + "#" + (todo.pieceName ?? "whole") }
    // What a TODO run quotes for skipped: the user's own answers and change requests, not the detail or another AI's answer.
    static func todoUserText(_ todo: TodoItem) -> String {
        todo.notes.filter { $0.by == nil && ($0.kind == .answer || $0.kind == .feedback) }.map(\.text).joined(separator: "\n")
    }

    // goal_update: states with their reasons, checked against the rules; new items may be added, none dropped or reworded.
    // `userText`: the user's own message this turn ("" in a turn the app started); `commitExists`: a hash in evidence is real.
    mutating func apply(_ arguments: [String: Any], by: String, userText: String, commitExists: (String) -> Bool, now: Date = Date()) -> String? {
        let updates = arguments["updates"] as? [[String: Any]] ?? []
        var next = self
        for update in updates {
            guard let id = (update["id"] as? Int) ?? (update["id"] as? NSNumber)?.intValue ?? (update["id"] as? String).flatMap({ Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "# "))) }),
                  let i = next.items.firstIndex(where: { $0.id == id }) else { return "Unknown item id: \(update["id"] ?? "none"). Items: " + items.map { "#\($0.id)" }.joined(separator: ", ") }
            guard let state = (update["state"] as? String).flatMap(Item.State.init(rawValue:)) else { return "Item #\(id): state must be todo, doing, done, blocked or skipped." }
            let evidence = (update["evidence"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let reason = (update["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            switch state {
            case .done:
                guard evidence.count >= 8 else {
                    return "Item #\(id): done needs evidence (the commit hash, the test command and its result, or the file made). Without it the item stays open."
                }
                let hashes = Self.hashes(in: evidence)
                if let missing = hashes.first(where: { !commitExists($0) }) { return "Item #\(id): commit \(missing) is not in this repository. Name a real commit." }
            case .blocked:
                guard reason.count >= 8 else { return "Item #\(id): blocked needs the reason: what only the user can do (an OS permission, a real device, a secret, a decision)." }
            case .skipped:
                let quote = (update["user_quote"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard Self.squeezed(quote).count >= 4, !userText.isEmpty, Self.squeezed(userText).contains(Self.squeezed(quote)) else {
                    return "Item #\(id): only the user can drop an item. Quote the user's own words from this turn's message in user_quote; you may not skip it yourself."
                }
            case .todo, .doing: break
            }
            next.items[i].move(to: state, now: now)
            next.items[i].evidence = state == .done ? String(evidence.prefix(400)) : nil
            next.items[i].reason = state == .blocked || state == .skipped ? String((state == .skipped ? (update["user_quote"] as? String ?? reason) : reason).prefix(300)) : nil
            next.items[i].by = by; next.items[i].updatedAt = now
        }
        if let added = arguments["add"] {
            guard let rows = Self.parseItems(added, from: (next.items.map(\.id).max() ?? 0) + 1), next.items.count + rows.count <= Self.maxItems else {
                return "add: 1-\(Self.maxItems) items in all, each {text, done_when}."
            }
            next.items += rows
        }
        guard !updates.isEmpty || arguments["add"] != nil else { return "Nothing to change: give updates or add." }
        if next.pausedBy == "blocked", !next.open.isEmpty { next.pausedBy = nil }
        next.settle(now: now)
        self = next
        return nil
    }

    // Commit hashes named in evidence (7-40 hex characters with at least one letter and one digit, alone as a word).
    static func hashes(in text: String) -> [String] {
        text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { word in
            (7...40).contains(word.count) && word.allSatisfy(\.isHexDigit) && word.contains(where: \.isLetter) && word.contains(where: \.isNumber)
        }
    }
    static func squeezed(_ text: String) -> String { text.lowercased().filter { !$0.isWhitespace && !"\"'“”‘’.,!?~".contains($0) } }

    // The turn the app starts by itself to go on with the goal (shown as the user's line, never typed by the user).
    public static let resumeMark = "▶ Goal"
    static func resumeText(_ goal: ChatGoal) -> String {
        resumeMark + L(" 이어서 · 남은 \(goal.open.count)개", " continues · \(goal.open.count) left")
    }
    static func isResume(_ question: String) -> Bool { question.hasPrefix(resumeMark) }

    // What every project work turn reads about the goal: the checklist and its rules, or how to start one. `todo`: a TODO's run,
    // whose checklist the app made and whose task_done waits for it.
    static func note(_ goal: ChatGoal?, fullAuto: Bool, todo: Bool = false) -> String {
        if let goal, goal.live {
            return """
            [Goal: \(goal.title)] The checklist the user agreed to. The app ends this work only when every item is done (with evidence) or blocked;
            it sends you back while any item is todo or doing, so do not stop early and do not shrink the plan.
            \(goal.listing)
            Rules: update items with goal_update as you go (doing when you start one, done with evidence: commit hash, test command and result, or file).
            Items cannot be removed or reworded; add new ones with goal_update add. skipped only when the user said so this turn (quote them).
            blocked only for what only the user can do (OS permission, real device, secret, outside decision): mark it blocked with the reason and go
            on with the other items; ask your questions once, at the end, after every other item is done or blocked.
            The goal list above is what the user sees; work_plan is only a detailed log under the current goal item. Keep goal_update current; do not restate the goal items as work_plan steps.
            """ + (fullAuto ? "\n[Goal + full auto] Where the rules above say to report and ask or to stop, record the item as blocked instead and continue with the rest." : "")
                + (todo ? """

                This checklist was made by the app from the TODO's steps and done-when lines (and the user's change requests). goal_set is not available. \
                Call task_done only after every item is done with evidence or blocked; task_done is refused while any item is todo or doing. \
                Items blocked on the user are asked once by the app after the run; do not call task_ask for them.
                """ : "")
        }
        if todo, let goal, goal.finishedAt != nil {
            let ended = goal.open.isEmpty ? "Every item of this TODO's checklist is finished" : "The user ended this TODO's checklist; its open items are left"
            return "[Goal: \(goal.title)] \(ended):\n\(goal.listing)\nFinish what is left of the work and call task_done."
        }
        if todo {
            return "[Goal] Before you change anything, call goal_set with every numbered step and every done-when line of the TODO above, in order, without merging or shrinking them. task_done is refused without a goal."
        }
        return """
        [Goal] Before you change anything, call goal_set with the checklist of what this message asks you to finish. When it follows a plan agreed
        earlier in the chat, copy every item of that plan, in its order, without merging or shrinking them; one item is enough for one small change.
        The app then keeps the work going until every item is done with evidence or blocked on the user. Skip goal_set only when you change nothing.
        """
    }
}

// goal_set / goal_update: only for the live attempt of a project turn, like work_plan. The session belongs to the turn's run;
// its goal is saved with the chat on every change.
public final class GoalLink: ToolProvider {
    public static let shared = GoalLink()
    final class Session {
        let room: UUID
        let userText: String
        let root: String?
        let todoKey: String?   // a TODO's run: the goal the AI sets is that TODO's, kept by its next attempts
        var goal: ChatGoal?
        let save: (ChatGoal) -> Void
        init(room: UUID, userText: String, root: String?, todoKey: String?, goal: ChatGoal?, save: @escaping (ChatGoal) -> Void) {
            self.room = room; self.userText = userText; self.root = root; self.todoKey = todoKey; self.goal = goal; self.save = save
        }
    }
    private let lock = NSLock()
    private var sessions: [UUID: Session] = [:]   // by project run id
    public var active: Bool { lock.lock(); defer { lock.unlock() }; return !sessions.isEmpty }
    public func tools() -> [[String: Any]] { [] }
    // task_done waits for the goal (TODO Goal 2/4). AIProjects cannot see the goal, so it asks here; set before any session opens.
    init() { TaskLink.shared.doneGate = { [unowned self] in self.doneRefusal($0) } }

    func open(run: UUID, room: UUID, userText: String, root: String?, todoKey: String? = nil, goal: ChatGoal?, save: @escaping (ChatGoal) -> Void) {
        lock.lock(); sessions[run] = Session(room: room, userText: userText, root: root, todoKey: todoKey, goal: goal, save: save); lock.unlock()
    }
    // Why task_done may not be recorded: no goal yet, or items still todo or doing. Items blocked on the user do not hold it (the
    // app asks them after the run). A run without a goal session (a model on this Mac leads, a sub-room) as before.
    func doneRefusal(_ context: ToolContext) -> String? {
        guard let run = ProjectWork.run(for: context) else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard let session = sessions[run.id], session.room == context.room else { return nil }
        guard let goal = session.goal else {
            return "Call goal_set first with every step and done-when line of this TODO, then work through it. task_done is refused without a goal."
        }
        // Ended by the user (the goal card's End): what is left is not the AI's to finish.
        let open = goal.open
        guard goal.finishedAt == nil, !open.isEmpty else { return nil }
        return "Not finished: " + open.map { "#\($0.id) \($0.text)" }.joined(separator: "; ")
            + ". Finish them (goal_update done with evidence) or mark what only the user can do as blocked, then call task_done again."
    }
    func close(run: UUID) { lock.lock(); sessions[run] = nil; lock.unlock() }
    func goal(run: UUID) -> ChatGoal? { lock.lock(); defer { lock.unlock() }; return sessions[run]?.goal }
    // The work loop's own changes (an item blocked after no progress, a usage wait): saved like the AI's.
    // Saved under the lock, so the chat gets the changes in the order they were made (save queues on the main thread).
    func change(run: UUID, _ edit: (inout ChatGoal) -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard let session = sessions[run], var goal = session.goal else { return }
        edit(&goal); session.goal = goal
        session.save(goal)
    }
    // The goal card's Pause and End while the goal's turn runs: the live copy changes too, so the work loop and the turn's last save
    // keep the user's choice. Main thread; the chat itself is changed by the caller.
    func userChange(room: UUID, _ edit: (inout ChatGoal) -> Void) {
        lock.lock(); defer { lock.unlock() }
        for session in sessions.values where session.room == room { if var goal = session.goal { edit(&goal); session.goal = goal } }
    }
    // What the chat keeps when a run saves its copy: the user's Pause or end, made on the main thread, always stays.
    static func merged(_ saved: ChatGoal?, _ incoming: ChatGoal) -> ChatGoal {
        guard let saved, saved.id == incoming.id, saved.pausedBy == "user", incoming.pausedBy != "user" else { return incoming }
        var kept = incoming
        kept.pausedBy = saved.pausedBy; kept.pauseReason = saved.pauseReason; kept.finishedAt = saved.finishedAt ?? incoming.finishedAt
        return kept
    }

    private func live(_ context: ToolContext) -> Session? {
        guard let run = ProjectWork.run(for: context), !run.isSubRoom else { return nil }
        lock.lock(); defer { lock.unlock() }
        return sessions[run.id].flatMap { $0.room == context.room ? $0 : nil }
    }

    public func tools(context: ToolContext) -> [[String: Any]] {
        guard live(context) != nil else { return [] }
        let row: [String: Any] = ["type": "object", "properties": ["text": ["type": "string"], "done_when": ["type": "string", "description": "What shows it is done"]],
                                  "required": ["text"], "additionalProperties": false]
        let update: [String: Any] = ["type": "object", "properties": [
            "id": ["type": "integer"], "state": ["type": "string", "enum": ChatGoal.Item.State.allCases.map(\.rawValue)],
            "evidence": ["type": "string", "description": "done: commit hash, test command and result, or file"],
            "reason": ["type": "string", "description": "blocked: what only the user can do"],
            "user_quote": ["type": "string", "description": "skipped: the user's own words from this turn's message"]],
            "required": ["id", "state"], "additionalProperties": false]
        return [
            ["name": "goal_set",
             "description": "Start this chat's goal: the checklist of what the user asked you to finish. With an agreed plan, copy every item without merging or shrinking. The app keeps the work going until each item is done with evidence or blocked on the user. Not allowed while a goal is still open.",
             "inputSchema": ["type": "object", "properties": ["title": ["type": "string"], "items": ["type": "array", "items": row, "minItems": 1, "maxItems": ChatGoal.maxItems]],
                             "required": ["title", "items"], "additionalProperties": false]],
            ["name": "goal_update",
             "description": "Change the goal's items: doing when you start one, done with evidence, blocked with what only the user can do, skipped only with the user's words. Add new items with add; items are never removed or reworded.",
             "inputSchema": ["type": "object", "properties": ["updates": ["type": "array", "items": update], "add": ["type": "array", "items": row]],
                             "additionalProperties": false]],
        ]
    }

    public func call(_ name: String, _ arguments: [String: Any], context: ToolContext) -> [String: Any] {
        guard let session = live(context) else { return Self.failure("No live project work for this goal.") }
        let by = context.asker?.name ?? "AI"
        lock.lock()
        var goal = session.goal
        let error: String?
        switch name {
        case "goal_set":
            if let current = goal, current.live {
                error = "A goal is still open (\(current.counts)): continue it. Add items with goal_update add; items cannot be removed.\n" + current.listing
            } else if let items = ChatGoal.parseItems(arguments["items"]) {
                let title = (arguments["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                goal = ChatGoal(title: title.isEmpty ? String(items[0].text.prefix(60)) : String(title.prefix(120)), items: items, by: by); error = nil
                goal?.todoKey = session.todoKey
            } else { error = "items must be 1-\(ChatGoal.maxItems) entries of {text, done_when}." }
        case "goal_update":
            if var current = goal, current.finishedAt == nil {
                let root = session.root
                error = current.apply(arguments, by: by, userText: session.userText) { hash in
                    guard let root else { return true }
                    return (try? ProjectProcess.git(["cat-file", "-e", hash + "^{commit}"], root: root)) != nil
                }
                if error == nil { goal = current }
            } else { error = "No open goal: start one with goal_set." }
        default: error = "Unknown tool: " + name
        }
        if let error { lock.unlock(); return Self.failure(error) }
        session.goal = goal
        if let goal { session.save(goal) }
        lock.unlock()
        guard let goal else { return Self.failure("No goal.") }
        let left = goal.open
        let next = goal.finishedAt != nil ? "Goal finished: every item done."
            : left.isEmpty ? "Only items blocked on the user are left: ask the user once, at the end of your answer."
            : "Still open: " + left.map { "#\($0.id)" }.joined(separator: ", ") + ". Keep working; the app sends you back while any is open."
        return ["content": [["type": "text", "text": "Goal \(goal.counts).\n\(goal.listing)\n\(next)"]], "isError": false]
    }

    static func failure(_ text: String) -> [String: Any] { ["content": [["type": "text", "text": text]], "isError": true] }
}

// GoalRun: after a turn, a goal still open starts the next turn by itself (the time limit or a failure that moved something
// ended it), at the first usage reset when every AI was out, and after the app starts again. Stop pauses it; a failure that
// moved nothing, or only the user's items left, waits for the user.
extension Discussion {
    // Work waits while another chat or TODO holds the project (the chat says so) and starts when it is free. nil: stopped
    // while waiting. `wait` false (a TODO's own run): the busy error as before.
    // `holder`: who holds the project, named in the status while it waits. `turn`: the answer's values (its folders).
    func acquireWaiting(_ turn: TurnContext, _ id: UUID, _ index: Int, wait: Bool, holder: String = "", cancellation: DebateCancellation) throws -> (locks: [String], waited: Bool)? {
        var waited = false
        while true {
            if wait && cancellation.isCancelled { return nil }
            do { return (try ProjectWork.acquire(turn.workspace), waited) }
            catch let error where wait && ProjectWork.isBusy(error.localizedDescription) {
                if cancellation.isCancelled { return nil }
                if !waited {
                    waited = true
                    changeTurn(id, index) {
                        $0.status = holder.isEmpty
                            ? L("다른 작업이 이 프로젝트를 쓰는 중이라 목표가 기다리는 중이에요. 끝나면 자동으로 시작해요. 멈추려면 중지를 누르세요.",
                                "Another job is using this project, so the goal waits. It starts by itself when that ends; press Stop to stop it.")
                            : L("\(holder)이(가) 이 프로젝트를 쓰는 중이라 목표가 기다리는 중이에요. 끝나면 자동으로 시작해요. 멈추려면 중지를 누르세요.",
                                "\(holder) is using this project, so the goal waits. It starts by itself when that ends; press Stop to stop it.")
                        $0.lastActivityAt = Date()
                    }
                }
                Thread.sleep(forTimeInterval: Self.goalWaitStep)
            }
        }
    }
    static var goalWaitStep: TimeInterval = 1
    static var goalResumeDelay: TimeInterval = 2
    static var goalLaunchDelay: TimeInterval = 30
    static var goalResetMargin: TimeInterval = 5

    // A turn ended (main thread, runFinished): the user's Stop pauses the goal, otherwise its next turn may start.
    func goalAfterRun(_ room: UUID, stopped: Bool) {
        guard host == nil, var goal = conversation(room).goal, goal.finishedAt == nil else { return }
        if stopped {
            guard goal.pausedBy == nil || goal.pausedBy == "blocked" else { return }
            goal.pausedBy = "user"; goal.pauseReason = L("네가 멈췄어요", "You stopped it")
            change(room, save: true) { $0.goal = goal }
            return
        }
        guard goal.active, !todoHolds(room) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.goalResumeDelay) { [weak self] in self?.resumeGoal(room) }
    }
    // A TODO's chat while its TODO is not done or cancelled: its next attempt is the scheduler's to start, never the goal's, so the
    // two never open turns in the same chat.
    func todoHolds(_ room: UUID) -> Bool {
        holdingTodo(room) != nil
    }
    fileprivate func holdingTodo(_ room: UUID) -> TodoItem? {
        TodoStore.shared.current.items.first { $0.room == room && $0.state != .done && $0.state != .cancelled }
    }

    // The goal's next turn, when nothing else runs or waits in this chat: a message the user sent meanwhile goes first, and
    // the goal goes on after it. `fresh` (Go on, app start): no look back at the last turn.
    func resumeGoal(_ room: UUID, fresh: Bool = false) {
        guard host == nil, conversations.contains(where: { $0.id == room }), !runningRooms.contains(room),
              conversation(room).queued?.isEmpty != false, !todoHolds(room) else { return }
        let chat = conversation(room)
        guard var goal = chat.goal, goal.active, chat.workspace?.project != nil, chat.meetingOf == nil, chat.subOf == nil,
              Self.modernModes, configuration(of: room).mode == 0 else { return }
        func pause(_ why: String) { goal.pausedBy = "error"; goal.pauseReason = String(why.prefix(300)); change(room, save: true) { $0.goal = goal } }
        if let at = goal.resumeAt {
            if at > Date() {
                DispatchQueue.main.asyncAfter(deadline: .now() + at.timeIntervalSinceNow + Self.goalResetMargin) { [weak self] in self?.resumeGoal(room) }
                return
            }
        } else if !fresh, let last = chat.turns.last, goal.turnMoved != true, last.error != nil || ChatGoal.isResume(last.question) {
            // A failed turn, or a turn the app started, that moved nothing: the next one would go the same way. The user reads
            // why and presses Go on (or writes) when it can work again.
            return pause(last.error ?? L("지난 자동 턴에서 진전이 없었어요.", "The last turn the app started moved nothing."))
        }
        // A model on this Mac picked for the chat does not keep goals (a cloud AI checks its work): no turn that could not move.
        if let picked = configuration(of: room).soloAccountID, model.accounts.first(where: { $0.id == picked })?.isLocal == true {
            return pause(L("로컬 모델이 골라져 있어서 Goal을 이어서 하지 않아요. 클라우드 AI를 고르고 계속을 눌러 주세요.",
                           "A local model is picked, so the goal does not go on. Pick a cloud AI and press Go on."))
        }
        // No free place now (other chats answering): later, nothing counted.
        guard runningRooms.count + subWaiting.count < Self.maxRunning, !importingMaterials else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.resumeGoal(room) }
            return
        }
        goal.resumeAt = nil; goal.turnMoved = false
        change(room, save: true) { $0.goal = goal }
        let note = "[Goal resumed by the app] The user did not type this message: the app started this turn because the goal is not finished. Continue with the open items.\n"
        if let why = startTurn(room: room, question: ChatGoal.resumeText(goal), forced: .work, extra: note) { return pause(why) }
        change(room, save: true) { c in let count = (c.goal?.resumes ?? 0) + 1; c.goal?.resumes = count }
    }

    func resumeGoalsAtLaunch() {
        guard host == nil, conversations.contains(where: { $0.goal?.active == true }) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.goalLaunchDelay) { [weak self] in
            guard let self else { return }
            for chat in self.conversations where chat.goal?.active == true && !self.todoHolds(chat.id) { self.resumeGoal(chat.id, fresh: true) }
        }
    }

    // The goal card's buttons: pause (no turn starts by itself) or go on again.
    func pauseGoal(_ room: UUID) {
        guard var goal = conversation(room).goal, goal.finishedAt == nil else { return }
        let why = L("네가 멈췄어요", "You paused it")
        goal.pausedBy = "user"; goal.pauseReason = why
        GoalLink.shared.userChange(room: room) { $0.pausedBy = "user"; $0.pauseReason = why }
        change(room, save: true) { $0.goal = goal }
    }
    func continueGoal(_ room: UUID) {
        guard var goal = conversation(room).goal, goal.finishedAt == nil else { return }
        // Items the user was asked about go back to work: the user answered by pressing it.
        if goal.open.isEmpty { for i in goal.items.indices where goal.items[i].state == .blocked { goal.items[i].move(to: .todo) } }
        goal.pausedBy = nil; goal.pauseReason = nil; goal.resumeAt = nil; goal.stale = 0; goal.turnMoved = nil
        change(room, save: true) { $0.goal = goal }
        resumeGoal(room, fresh: true)
    }
    // How many cards show right above the goal card in this chat: TODO cards, approval and sub-room cards, the message box's
    // waiting line (one, however many messages wait).
    func cardsAboveGoal(_ room: UUID, requests: [ProjectApproval] = ProjectCenter.shared.requests, todos: [TodoItem] = TodoStore.shared.snapshot.items) -> Int {
        requests.filter { $0.room == room || splitPlans[$0.id]?.room == room }.count + gatheredApprovals(room, requests).count + openSplits(room).count
            + todos.filter { ($0.state == .review || $0.state == .needsYou) && ($0.room == room || $0.originRoom == room) }.count
            + ((conversation(room).queued ?? []).isEmpty && (steering[room] ?? []).isEmpty ? 0 : 1)
    }
    // Ends the goal for good (the goal card's … menu): kept in the chat file as finished, nothing starts again.
    func dropGoal(_ room: UUID) {
        guard var goal = conversation(room).goal, goal.finishedAt == nil else { return }
        let now = Date(), why = L("네가 끝냈어요", "You ended it")
        goal.finishedAt = now; goal.pausedBy = "user"; goal.pauseReason = why
        GoalLink.shared.userChange(room: room) { $0.finishedAt = now; $0.pausedBy = "user"; $0.pauseReason = why }
        change(room, save: true) { $0.goal = goal }
    }
}

// When the goal card folds and unfolds by itself: it unfolds once when the user has something to do or the goal stops (more
// blocked items, pausedBy set), folds once when another card shows up above the message box (approval, sub-rooms, TODO, waiting
// messages) so the chat keeps its room in a 480pt window, and both at once unfold: missing what the user must do is worse.
// Otherwise the user's own fold stays until the state changes again; a card going away unfolds nothing.
enum GoalFoldRule {
    struct Key: Equatable {
        var paused: String?
        var blocked: Int
        init(paused: String? = nil, blocked: Int = 0) { self.paused = paused; self.blocked = blocked }
        init(_ goal: ChatGoal) { self.init(paused: goal.pausedBy, blocked: goal.blocked.count) }
    }
    // What the card last saw in a room (onChange compares it): which goal, its key, how many cards above it.
    struct Seen: Equatable {
        var room: UUID
        var goal: UUID
        var key: Key
        var others: Int
    }
    // A room seen for the first time (a new goal, another chat opened, the app started) unfolds only when the goal waits for the
    // user's part or stopped by an error: an item blocked while the AIs go on, or the user's own pause, is nothing new to act on.
    // `others`: how many cards show above it; one more (also while another already shows) folds it.
    static func unfolded(_ unfolded: Bool, last: Key?, now: Key, others: Int, othersBefore: Int) -> Bool {
        let changed = last.map { ($0.paused == nil && now.paused != nil) || now.blocked > $0.blocked } ?? (now.paused == "blocked" || now.paused == "error")
        if changed { return true }
        if others > othersBefore { return false }
        return unfolded
    }
}

// Right above the message box, outside the scroll, while the chat's goal is not finished: one list (the goal's items), the item in
// progress with what runs in it now, and pause / go on; ending it is in the … menu. Folded by default (GoalFoldRule).
// (Fold state in an ObservableObject: this Mac's Command Line Tools cannot build SwiftUI's @State macro.) Kept per chat while
// the app runs, outside the view: the board, a Space or another chat in between does not unfold what the user folded.
final class GoalFold: ObservableObject {
    static let shared = GoalFold()
    @Published private var open: [UUID: Bool] = [:]
    private var seen: [UUID: GoalFoldRule.Seen] = [:]
    func unfolded(_ room: UUID) -> Bool { open[room] ?? GoalDock.startsUnfolded }
    func toggle(_ room: UUID) { open[room] = !unfolded(room) }
    func see(_ now: GoalFoldRule.Seen) {
        // A new goal in the chat starts over: folded, seen for the first time.
        var last = seen[now.room]
        if last != nil && last?.goal != now.goal { last = nil; open[now.room] = nil }
        seen[now.room] = now
        let next = GoalFoldRule.unfolded(unfolded(now.room), last: last?.key, now: now.key, others: now.others, othersBefore: last?.others ?? 0)
        if next != unfolded(now.room) { open[now.room] = next }
    }
}
struct GoalDock: View {
    @ObservedObject var discussion: Discussion
    @ObservedObject private var center = ProjectCenter.shared
    @ObservedObject private var todos = TodoStore.shared
    @ObservedObject private var layout = ChatLayout.shared
    @ObservedObject private var fold = GoalFold.shared
    static var startsUnfolded = false   // previews
    // Unfolded rows before the list scrolls: fewer in a short window, where approval cards and the message box need the room.
    static func shownRows(short: Bool) -> Int { short ? 3 : 6 }

    var body: some View {
        let chat = discussion.current
        if let goal = chat.goal, goal.finishedAt == nil {
            // Only a turn still running has live steps; times count up only then (like the turn's Steps card).
            let turn = chat.turns.last.flatMap { $0.status.isEmpty ? nil : $0 }
            let seen = GoalFoldRule.Seen(room: chat.id, goal: goal.id, key: .init(goal), others: discussion.cardsAboveGoal(chat.id, requests: center.requests, todos: todos.snapshot.items))
            TimelineView(.periodic(from: .now, by: turn != nil ? 1 : 3600)) { context in
                card(goal, sub: Self.sub(turn?.plan), running: turn != nil, now: context.date, unfolded: fold.unfolded(chat.id))
            }
            .onAppear { fold.see(seen) }
            .onChange(of: seen) { fold.see($0) }
        }
    }

    private func card(_ goal: ChatGoal, sub: (text: String, since: Date?)?, running: Bool, now: Date, unfolded: Bool) -> some View {
        let doing = goal.items.first { $0.state == .doing }
        let count = "Goal \(goal.doneCount)/\(goal.items.count)"
        let phase = Self.phase(goal), shownRows = Self.shownRows(short: layout.short)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                // The whole line folds and unfolds (the chevron alone is too small to hit); a button keeps keyboard and VoiceOver.
                Button { withAnimation(.easeInOut(duration: 0.15)) { fold.toggle(discussion.currentID) } } label: { HStack(spacing: 8) {
                    Self.icon(phase)
                    if unfolded {
                        Text(count + " · " + goal.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    } else {
                        Text(count).font(.system(size: 12, weight: .semibold)).fixedSize()
                        // Paused, or waiting for a usage reset: why it waits, not an item that looks in progress.
                        if let state = Self.state(goal) {
                            Text(state).foregroundStyle(phase == .error ? Color.red : Color.secondary).lineLimit(1)
                        } else {
                            if let doing { Text("#\(doing.id) " + doing.text).lineLimit(1) }
                            if let sub { Text("· " + sub.text).foregroundStyle(.secondary).lineLimit(1) }
                        }
                    }
                    Spacer(minLength: 4)
                    if !unfolded, phase == .running, let doing, let time = Self.duration(doing, now: now, running: running) {
                        Text(time).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                    }
                    Image(systemName: unfolded ? "chevron.down" : "chevron.up").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help(unfolded ? L("접기", "Fold") : (goal.pauseReason.map { $0 + "\n" } ?? "") + L("체크리스트 보기", "Show the checklist"))
                if let item = discussion.holdingTodo(discussion.currentID) {
                    Text(L("TODO 체크리스트", "TODO checklist")).foregroundStyle(.secondary).fixedSize()
                    Button(L("보드 열기", "Open board")) {
                        let project = todos.snapshot.lists.first { $0.id == item.listID }?.project
                        discussion.openBoard(project: project.map(SidebarProjects.key), tab: .todo)
                    }.buttonStyle(.link).fixedSize()
                } else { buttons(goal) }
            }
            .font(.system(size: 12))
            if unfolded {
                // Why it waits stays in sight above the list (an error's reason is not in any row).
                if phase != .running, let state = Self.state(goal) {
                    Text(state).font(.system(size: 11)).foregroundStyle(phase == .error ? Color.red : Color.secondary).lineLimit(2).padding(.leading, 22)
                }
                let rows = VStack(alignment: .leading, spacing: 4) {
                    // Several items may be doing at once: what runs now goes under the first, as in the folded line.
                    ForEach(goal.items) { item in row(item, sub: item.id == doing?.id ? sub : nil, running: running, now: now) }
                }
                if goal.items.count > shownRows {
                    // Six rows (three in a short window), and the line of what runs now under the item in progress.
                    ScrollView { rows.frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(height: CGFloat(shownRows) * 19 + (running && doing != nil && sub != nil ? 18 : 0))
                } else { rows }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Self.tint(phase).opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .padding(.bottom, 2)
    }

    private func buttons(_ goal: ChatGoal) -> some View {
        let room = discussion.currentID
        return HStack(spacing: 6) {
            if goal.pausedBy == nil {
                Button(L("멈추기", "Pause")) { discussion.pauseGoal(room) }
                    .help(L("다음 턴이 저절로 시작되지 않아요. 지금 답하는 중이면 Stop도 눌러 주세요.", "No turn starts by itself. Press Stop too if it is answering now."))
            } else {
                Button(L("계속", "Go on")) { discussion.continueGoal(room) }.buttonStyle(.borderedProminent)
                    .disabled(discussion.runningRooms.contains(room))
            }
            // Ending is for good: kept out of reach of the Pause button.
            Menu {
                Button(L("Goal 끝내기 (남은 항목은 하지 않아요)", "End the goal (the open items are left)")) { discussion.dropGoal(room) }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(L("더 보기", "More"))
        }
        .controlSize(.small)
    }

    private func row(_ item: ChatGoal.Item, sub: (text: String, since: Date?)?, running: Bool, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Self.mark(item.state).frame(width: 14)
                Text("#\(item.id) " + item.text).strikethrough(item.state == .skipped)
                    .foregroundStyle(item.state == .done || item.state == .skipped ? .secondary : .primary).lineLimit(1).layoutPriority(1)
                // The reason and the evidence are in the help: on the same line they cut the item's text short.
                if item.state == .blocked {
                    Text(L("네가 할 일", "for you")).font(.system(size: 10, weight: .semibold)).foregroundStyle(.orange).fixedSize()
                }
                Spacer(minLength: 8)
                // Fixed size: the text's layout priority squeezed the time to one character a line ("7 : 4 6").
                if let time = Self.duration(item, now: now, running: running) { Text(time).foregroundStyle(.secondary).monospacedDigit().fixedSize() }
            }
            .contentShape(Rectangle()).help(Self.tip(item))
            if running, let sub {
                HStack(spacing: 6) {
                    Text(sub.text).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 8)
                    if let since = sub.since { Text(Self.clock(now.timeIntervalSince(since))).foregroundStyle(.secondary).monospacedDigit().fixedSize() }
                }
                .font(.system(size: 11)).padding(.leading, 20)
            }
        }
        .font(.system(size: 12))
    }

    // A row's whole text (the row shows one line): the item, what the user must do or why it was skipped, what shows it done and
    // when it counts as done. The phone's goal sheet shows the same lines.
    static func tip(_ item: ChatGoal.Item) -> String { (["#\(item.id) " + item.text] + notes(item)).joined(separator: "\n") }
    static func notes(_ item: ChatGoal.Item) -> [String] {
        var lines: [String] = []
        if let reason = item.reason { lines.append((item.state == .blocked ? L("네가 할 일: ", "For you: ") : L("이유: ", "Why: ")) + reason) }
        if let evidence = item.evidence { lines.append(L("근거: ", "Evidence: ") + evidence) }
        if let done = item.doneWhen { lines.append(L("완료 기준: ", "Done when: ") + done) }
        return lines
    }

    // The card for the phone page (RemoteChats.chat), shown when the Mac shows it. A time still counting up goes as its start
    // (`since`, epoch s) for the page to count: a string that changes each second would change every poll's body (its ETag).
    static func remote(_ d: Discussion, _ room: UUID) -> [String: Any]? {
        guard let chat = d.conversations.first(where: { $0.id == room }), let goal = chat.goal, goal.finishedAt == nil else { return nil }
        let running = chat.turns.last.map { !$0.status.isEmpty } ?? false
        let epoch = { (date: Date?) in date.map { Int($0.timeIntervalSince1970) } }
        var out: [String: Any] = ["title": goal.title, "done": goal.doneCount, "total": goal.items.count, "phase": "\(phase(goal))",
                                  "todo": d.holdingTodo(room) != nil]
        out["state"] = state(goal)
        out["items"] = goal.items.map { item -> [String: Any] in
            var row: [String: Any] = ["id": item.id, "text": item.text, "state": item.state.rawValue, "notes": notes(item)]
            if let started = item.started, let ended = item.ended { row["time"] = clock(ended.timeIntervalSince(started)) }
            else if running, item.state == .doing { row["since"] = epoch(item.started) }
            return row
        }
        if running, let sub = sub(chat.turns.last?.plan) { var line: [String: Any] = ["text": sub.text]; line["since"] = epoch(sub.since); out["sub"] = line }
        return out
    }

    // What runs now in the item in progress: the running turn's step in progress (an app step such as the review comes last
    // in the plan, so it wins), its project_run line when it has one. Goal items and steps are not linked (one list, not a tree).
    static func sub(_ plan: [WorkStep]?) -> (text: String, since: Date?)? {
        guard let step = plan?.last(where: { $0.status == .doing }) else { return nil }
        if let line = step.sub { return (line, step.subStarted) }
        return (step.text, step.started)
    }

    // The folded line's look by state: working, going on at a time (every AI out of usage), waiting for the user, stopped by an
    // error, paused by the user.
    enum Phase: Equatable { case running, resumes, waiting, error, paused }
    static func phase(_ goal: ChatGoal) -> Phase {
        switch goal.pausedBy {
        case nil: return goal.resumeAt == nil ? .running : .resumes
        case "blocked": return .waiting
        case "error": return .error
        default: return .paused
        }
    }
    static func state(_ goal: ChatGoal) -> String? {
        switch phase(goal) {
        case .running: return nil
        case .resumes: return goal.resumeAt.map { L("\(ChatTime.stamp($0))에 이어서", "goes on at \(ChatTime.stamp($0))") }
        case .waiting:
            let mine = L("네가 할 일 \(goal.blocked.count)개", "\(goal.blocked.count) for you")
            return firstLine(goal.blocked.first?.reason).map { mine + " · " + $0 } ?? mine
        case .error: return L("오류: ", "Error: ") + (firstLine(goal.pauseReason) ?? L("알 수 없음", "unknown"))
        case .paused: return L("멈춤", "paused")
        }
    }
    // One line of a reason, its start only (the line truncates the rest; the full text is in the row or the help).
    static func firstLine(_ text: String?) -> String? {
        guard let line = text?.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces), !line.isEmpty else { return nil }
        return line.count > 80 ? String(line.prefix(80)) + "…" : line
    }
    static func tint(_ phase: Phase) -> Color {
        switch phase {
        case .running, .resumes: return .accentColor
        case .waiting: return .orange
        case .error: return .red
        case .paused: return .gray
        }
    }
    static func icon(_ phase: Phase) -> some View {
        let symbol: String = {
            switch phase {
            case .running: return "target"
            case .resumes: return "clock"
            case .waiting: return "hand.raised.fill"
            case .error: return "exclamationmark.triangle.fill"
            case .paused: return "pause.circle.fill"
            }
        }()
        return Image(systemName: symbol).foregroundStyle(tint(phase)).frame(width: 14)
    }
    static func mark(_ state: ChatGoal.Item.State) -> some View {
        let (symbol, color): (String, Color) = {
            switch state {
            case .done: return ("checkmark", .green)
            case .doing: return ("circle.dashed", .accentColor)
            case .todo: return ("circle", .secondary)
            case .blocked: return ("pause.circle", .orange)
            case .skipped: return ("minus", .secondary)
            }
        }()
        return Image(systemName: symbol).font(.system(size: 11, weight: state == .done ? .bold : .regular)).foregroundStyle(color)
    }
    // Done, blocked or skipped: how long it took. Doing: so far, only while a turn runs. No start time (older chats): nothing.
    static func duration(_ item: ChatGoal.Item, now: Date, running: Bool) -> String? {
        guard let started = item.started else { return nil }
        if let ended = item.ended { return clock(ended.timeIntervalSince(started)) }
        return running && item.state == .doing ? clock(now.timeIntervalSince(started)) : nil
    }
    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
