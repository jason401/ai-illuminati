import Foundation
import AIChatRecords
import AILocalization
import AIProjects

// GoalRun: after a turn, a goal still open starts the next turn by itself (the time limit or a failure that moved something
// ended it), at the first usage reset when every AI was out, and after the app starts again. Stop pauses it; a failure that
// moved nothing, or only the user's items left, waits for the user.
// A goal is not a ChatRun but a loop over the chat's runs (docs/AICHAT_INTERNAL_PLAN.md 7, E5f), so it sits beside
// RunScheduler and SplitScheduler on the host Discussion (`goals`, made on first use; a worker never has one). The goal itself
// stays in the chat (`Conversation.goal`), its computing in `ChatGoal`, a running answer's session in `GoalLink`. What it needs
// of the chat comes through `GoalSchedulerHost`.
protocol GoalSchedulerHost: AnyObject {
    var conversations: [Conversation] { get }
    var runningRooms: Set<UUID> { get }
    var hasWorkSlot: Bool { get }   // a free place to answer (Discussion.hasWorkSlot), so the goal never reads the sub-rooms itself
    var model: any ChatSettings { get }
    // The cards above the goal card (cardsAbove): the screen's approval, sub-room and waiting-message state.
    var splitPlans: [UUID: Split] { get }
    var steering: [UUID: [(message: QueuedMessage, text: String)]] { get }
    func conversation(_ room: UUID) -> Conversation
    func change(_ id: UUID, save: Bool, _ edit: @escaping (inout Conversation) -> Void)
    func configuration(of room: UUID) -> ChatConfiguration
    func startTurn(room id: UUID, question: String, mentioned: [String], images: [ChatImage], forced: RouteChoice?, extra: String) -> String?
    func gatheredApprovals(_ main: UUID, _ requests: [ProjectApproval]) -> [ProjectApproval]
    func openSplits(_ main: UUID) -> [Split]
}

final class GoalScheduler {
    private weak var host: (any GoalSchedulerHost)?   // weak, as in the other two schedulers: a block that holds one can outlive the host
    static var resumeDelay: TimeInterval = 2
    static var launchDelay: TimeInterval = 30
    static var resetMargin: TimeInterval = 5

    init(host: any GoalSchedulerHost) { self.host = host }

    // One live wake per room. A startup, usage or slot timer must not resume a replacement goal.
    private var pending: [UUID: UUID] = [:]
    private func schedule(_ room: UUID, goal: UUID, after delay: TimeInterval, fresh: Bool = false) {
        let ticket = UUID()
        pending[room] = ticket
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.pending[room] == ticket else { return }
            self.pending[room] = nil
            guard self.host?.conversation(room).goal?.id == goal else { return }
            self.resume(room, fresh: fresh)
        }
    }

    // A turn ended (main thread, runFinished): the user's Stop pauses the goal, otherwise its next turn may start.
    func afterRun(_ room: UUID, stopped: Bool) {
        pending[room] = nil
        guard let host, var goal = host.conversation(room).goal, goal.finishedAt == nil else { return }
        if stopped {
            guard goal.pausedBy == nil || goal.pausedBy == "blocked" else { return }
            goal.pausedBy = "user"; goal.pauseReason = L("네가 멈췄어요", "You stopped it")
            host.change(room, save: true) { $0.goal = goal }
            return
        }
        guard goal.active, !todoHolds(room) else { return }
        schedule(room, goal: goal.id, after: Self.resumeDelay)
    }
    // A TODO's chat while its TODO is not done or cancelled: its next attempt is the scheduler's to start, never the goal's, so the
    // two never open turns in the same chat.
    func todoHolds(_ room: UUID) -> Bool {
        Self.holdingTodo(room) != nil
    }
    static func holdingTodo(_ room: UUID) -> TodoItem? {
        TodoStore.shared.current.items.first { $0.room == room && $0.state != .done && $0.state != .cancelled }
    }

    // The goal's next turn, when nothing else runs or waits in this chat: a message the user sent meanwhile goes first, and
    // the goal goes on after it. `fresh` (Go on, app start): no look back at the last turn.
    func resume(_ room: UUID, fresh: Bool = false) {
        pending[room] = nil
        guard let host, host.conversations.contains(where: { $0.id == room }), !host.runningRooms.contains(room),
              host.conversation(room).queued?.isEmpty != false, !todoHolds(room) else { return }
        let chat = host.conversation(room)
        guard var goal = chat.goal, goal.active, chat.workspace?.project != nil, chat.meetingOf == nil, chat.subOf == nil,
              host.configuration(of: room).mode == 0 else { return }
        func pause(_ why: String) { goal.pausedBy = "error"; goal.pauseReason = String(why.prefix(300)); host.change(room, save: true) { $0.goal = goal } }
        if let at = goal.resumeAt {
            if at > Date() {
                schedule(room, goal: goal.id, after: at.timeIntervalSinceNow + Self.resetMargin)
                return
            }
        } else if !fresh, let last = chat.turns.last, goal.turnMoved != true, last.error != nil || ChatGoal.isResume(last.question) {
            // A failed turn, or a turn the app started, that moved nothing: the next one would go the same way. The user reads
            // why and presses Go on (or writes) when it can work again.
            return pause(last.error ?? L("지난 자동 턴에서 진전이 없었어요.", "The last turn the app started moved nothing."))
        }
        // A model on this Mac picked for the chat does not keep goals (a cloud AI checks its work): no turn that could not move.
        if let picked = host.configuration(of: room).soloAccountID, host.model.accounts.first(where: { $0.id == picked })?.isLocal == true {
            return pause(L("로컬 모델이 골라져 있어서 Goal을 이어서 하지 않아요. 클라우드 AI를 고르고 계속을 눌러 주세요.",
                           "A local model is picked, so the goal does not go on. Pick a cloud AI and press Go on."))
        }
        // No free place now (other chats answering): later, nothing counted.
        guard host.hasWorkSlot else {
            schedule(room, goal: goal.id, after: 60)
            return
        }
        goal.resumeAt = nil; goal.turnMoved = false
        host.change(room, save: true) { $0.goal = goal }
        let note = "[Goal resumed by the app] The user did not type this message: the app started this turn because the goal is not finished. Continue with the open items.\n"
        if let why = host.startTurn(room: room, question: ChatGoal.resumeText(goal), mentioned: [], images: [], forced: .work, extra: note) { return pause(why) }
        host.change(room, save: true) { c in let count = (c.goal?.resumes ?? 0) + 1; c.goal?.resumes = count }
    }

    func resumeAtLaunch() {
        guard let host else { return }
        for chat in host.conversations {
            guard let goal = chat.goal, goal.active, pending[chat.id] == nil else { continue }
            schedule(chat.id, goal: goal.id, after: Self.launchDelay, fresh: true)
        }
    }

    // The goal card's buttons: pause (no turn starts by itself) or go on again.
    func pause(_ room: UUID) {
        pending[room] = nil
        guard let host, var goal = host.conversation(room).goal, goal.finishedAt == nil else { return }
        let why = L("네가 멈췄어요", "You paused it")
        goal.pausedBy = "user"; goal.pauseReason = why
        GoalLink.shared.userChange(room: room) { $0.pausedBy = "user"; $0.pauseReason = why }
        host.change(room, save: true) { $0.goal = goal }
    }
    func goOn(_ room: UUID) {
        guard let host, var goal = host.conversation(room).goal, goal.finishedAt == nil else { return }
        // Items the user was asked about go back to work: the user answered by pressing it.
        if goal.open.isEmpty { for i in goal.items.indices where goal.items[i].state == .blocked { goal.items[i].move(to: .todo) } }
        goal.pausedBy = nil; goal.pauseReason = nil; goal.resumeAt = nil; goal.stale = 0; goal.turnMoved = nil
        host.change(room, save: true) { $0.goal = goal }
        resume(room, fresh: true)
    }
    // How many cards show right above the goal card in this chat: TODO cards, approval and sub-room cards, the message box's
    // waiting line (one, however many messages wait).
    func cardsAbove(_ room: UUID, requests: [ProjectApproval] = ProjectCenter.shared.requests, todos: [TodoItem] = TodoStore.shared.snapshot.items) -> Int {
        guard let host else { return 0 }
        return requests.filter { $0.room == room || host.splitPlans[$0.id]?.room == room }.count + host.gatheredApprovals(room, requests).count
            + host.openSplits(room).count
            + todos.filter { ($0.state == .review || $0.state == .needsYou) && ($0.room == room || $0.originRoom == room) }.count
            + ((host.conversation(room).queued ?? []).isEmpty && (host.steering[room] ?? []).isEmpty ? 0 : 1)
    }
    // Ends the goal for good (the goal card's … menu): kept in the chat file as finished, nothing starts again.
    func drop(_ room: UUID) {
        pending[room] = nil
        guard let host, var goal = host.conversation(room).goal, goal.finishedAt == nil else { return }
        let now = Date(), why = L("네가 끝냈어요", "You ended it")
        goal.finishedAt = now; goal.pausedBy = "user"; goal.pauseReason = why
        GoalLink.shared.userChange(room: room) { $0.finishedAt = now; $0.pausedBy = "user"; $0.pauseReason = why }
        host.change(room, save: true) { $0.goal = goal }
    }
}
