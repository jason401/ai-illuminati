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
        public init(id: Int, text: String, doneWhen: String? = nil, state: State = .todo) {
            self.id = id; self.text = text; self.doneWhen = doneWhen; self.state = state
        }
    }
    public var id = UUID()
    public var title: String
    public var items: [Item]
    public var createdAt = Date()
    public var createdBy: String?
    public var finishedAt: Date?
    public var pausedBy: String?         // "user" (Stop or the strip's button), "blocked" (only the user's items left), "error"
    public var pauseReason: String?
    public var stale: Int?               // goal checks in a row where nothing moved (the checklist, HEAD)
    public var resumeAt: Date?           // every AI out of usage: the next turn starts then
    public var turnMoved: Bool?          // the last turn moved the checklist or HEAD
    public var resumes: Int?             // turns the app started by itself (shown, never a limit)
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
            next.items[i].state = state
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

    // What every project work turn reads about the goal: the checklist and its rules, or how to start one.
    static func note(_ goal: ChatGoal?, fullAuto: Bool) -> String {
        if let goal, goal.live {
            return """
            [Goal: \(goal.title)] The checklist the user agreed to. The app ends this work only when every item is done (with evidence) or blocked;
            it sends you back while any item is todo or doing, so do not stop early and do not shrink the plan.
            \(goal.listing)
            Rules: update items with goal_update as you go (doing when you start one, done with evidence: commit hash, test command and result, or file).
            Items cannot be removed or reworded; add new ones with goal_update add. skipped only when the user said so this turn (quote them).
            blocked only for what only the user can do (OS permission, real device, secret, outside decision): mark it blocked with the reason and go
            on with the other items; ask your questions once, at the end, after every other item is done or blocked.
            """ + (fullAuto ? "\n[Goal + full auto] Where the rules above say to report and ask or to stop, record the item as blocked instead and continue with the rest." : "")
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
        var goal: ChatGoal?
        let save: (ChatGoal) -> Void
        init(room: UUID, userText: String, root: String?, goal: ChatGoal?, save: @escaping (ChatGoal) -> Void) {
            self.room = room; self.userText = userText; self.root = root; self.goal = goal; self.save = save
        }
    }
    private let lock = NSLock()
    private var sessions: [UUID: Session] = [:]   // by project run id
    public var active: Bool { lock.lock(); defer { lock.unlock() }; return !sessions.isEmpty }
    public func tools() -> [[String: Any]] { [] }

    func open(run: UUID, room: UUID, userText: String, root: String?, goal: ChatGoal?, save: @escaping (ChatGoal) -> Void) {
        lock.lock(); sessions[run] = Session(room: room, userText: userText, root: root, goal: goal, save: save); lock.unlock()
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
    // The strip's Pause and ✕ while the goal's turn runs: the live copy changes too, so the work loop and the turn's last save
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
    // `holder`: who holds the project, named in the status while it waits.
    func acquireWaiting(_ id: UUID, _ index: Int, wait: Bool, holder: String = "", cancellation: DebateCancellation) throws -> (locks: [String], waited: Bool)? {
        var waited = false
        while true {
            if wait && cancellation.isCancelled { return nil }
            do { return (try ProjectWork.acquire(activeWorkspace), waited) }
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
        guard goal.active else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.goalResumeDelay) { [weak self] in self?.resumeGoal(room) }
    }

    // The goal's next turn, when nothing else runs or waits in this chat: a message the user sent meanwhile goes first, and
    // the goal goes on after it. `fresh` (Go on, app start): no look back at the last turn.
    func resumeGoal(_ room: UUID, fresh: Bool = false) {
        guard host == nil, conversations.contains(where: { $0.id == room }), !runningRooms.contains(room),
              conversation(room).queued?.isEmpty != false else { return }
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
        if let picked = configuration(of: room).soloAccountID, model.accounts.first(where: { $0.id == picked })?.provider == .ollama {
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
            for chat in self.conversations where chat.goal?.active == true { self.resumeGoal(chat.id, fresh: true) }
        }
    }

    // The strip's buttons: pause (no turn starts by itself) or go on again.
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
        if goal.open.isEmpty { for i in goal.items.indices where goal.items[i].state == .blocked { goal.items[i].state = .todo } }
        goal.pausedBy = nil; goal.pauseReason = nil; goal.resumeAt = nil; goal.stale = 0; goal.turnMoved = nil
        change(room, save: true) { $0.goal = goal }
        resumeGoal(room, fresh: true)
    }
    // Ends the goal for good (the strip's ✕): kept in the chat file as finished, nothing starts again.
    func dropGoal(_ room: UUID) {
        guard var goal = conversation(room).goal, goal.finishedAt == nil else { return }
        let now = Date(), why = L("네가 끝냈어요", "You ended it")
        goal.finishedAt = now; goal.pausedBy = "user"; goal.pauseReason = why
        GoalLink.shared.userChange(room: room) { $0.finishedAt = now; $0.pausedBy = "user"; $0.pauseReason = why }
        change(room, save: true) { $0.goal = goal }
    }
}

// Above the open chat while its goal is not finished: the checklist's count, why it waits, and pause / go on / end.
// (Unfolded in an ObservableObject: this Mac's Command Line Tools cannot build SwiftUI's @State macro.)
private final class GoalFold: ObservableObject { @Published var unfolded = false }
struct GoalStrip: View {
    @ObservedObject var discussion: Discussion
    @StateObject private var fold = GoalFold()
    var body: some View {
        let room = discussion.currentID
        if let goal = discussion.current.goal, goal.finishedAt == nil {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "target").foregroundStyle(goal.pausedBy == nil ? Color.accentColor : Color.orange)
                    Button { fold.unfolded.toggle() } label: {
                        Text("Goal · " + goal.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    }.buttonStyle(.plain).help(L("체크리스트 보기", "Show the checklist"))
                    Text(goal.counts + (Self.state(goal).map { " · " + $0 } ?? "")).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    if goal.pausedBy == nil {
                        Button(L("멈추기", "Pause")) { discussion.pauseGoal(room) }
                            .help(L("다음 턴이 저절로 시작되지 않아요. 지금 답하는 중이면 Stop도 눌러 주세요.", "No turn starts by itself. Press Stop too if it is answering now."))
                    } else {
                        Button(L("계속", "Go on")) { discussion.continueGoal(room) }.buttonStyle(.borderedProminent)
                            .disabled(discussion.runningRooms.contains(room))
                    }
                    Button { discussion.dropGoal(room) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).help(L("Goal 끝내기 (남은 항목은 하지 않아요)", "End the goal (the open items are left)"))
                }
                if fold.unfolded {
                    ForEach(goal.items) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(Self.mark(item.state)).font(.system(size: 11))
                            Text("#\(item.id) " + item.text).font(.system(size: 11)).strikethrough(item.state == .skipped)
                            if let more = item.evidence ?? item.reason {
                                Text(more).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
            }
            .padding(8).background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 28).padding(.bottom, 4)
        }
    }
    static func state(_ goal: ChatGoal) -> String? {
        switch goal.pausedBy {
        case "user": return L("멈춤", "paused")
        case "blocked": return L("네 확인 기다리는 중", "waiting for you")
        case "error": return L("오류로 멈춤: ", "stopped by an error: ") + (goal.pauseReason ?? "")
        default: return goal.resumeAt.map { L("\(ChatTime.stamp($0))에 이어서", "goes on at \(ChatTime.stamp($0))") }
        }
    }
    static func mark(_ state: ChatGoal.Item.State) -> String {
        switch state { case .todo: return "○"; case .doing: return "◐"; case .done: return "●"; case .blocked: return "⏸"; case .skipped: return "–" }
    }
}
