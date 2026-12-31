import Foundation
import AIAccounts
import AIChatRecords
import AILocalization
import AIProjects

// When a project's coordinator chat answers without the user (docs/COORDINATOR.md): an agent's turn ended, a step waits for a
// usage reset or a busy project, the app started again. Like GoalScheduler it is a loop over the chat's runs, on the host
// Discussion (`coordinators`, made on first use; a worker never has one), reaching the chats through its host.
// Wakes are gathered: while the coordinator answers, or several agents end at once, one turn follows. A woken turn that
// changes nothing three times in a row pauses the coordinator until the user writes (the goal's "nothing moved", not a limit).
// The user's message answered without any change to the plan is reminded once (CoordinatorBrief.nudge); still nothing, the
// user is asked. Each coordinator turn's record ends with the tools its AI was offered and called (CoordinatorCenter.takeTrace).
protocol CoordinatorSchedulerHost: AnyObject {
    var conversations: [Conversation] { get }
    var runningRooms: Set<UUID> { get }
    var stoppingRooms: Set<UUID> { get set }
    var hasWorkSlot: Bool { get }
    var model: any ChatSettings { get }
    func conversation(_ room: UUID) -> Conversation
    func changeTurn(_ room: UUID, _ index: Int, save: Bool, _ edit: @escaping (inout ChatTurn) -> Void)
    func startTurn(room id: UUID, question: String, mentioned: [String], images: [ChatImage], forced: RouteChoice?, extra: String) -> String?
    func noteCoordinatorRun(_ run: UUID, room: UUID)   // an agent's answer found running after a restart tells its end again
}

final class CoordinatorScheduler {
    private weak var host: (any CoordinatorSchedulerHost)?
    static var gatherDelay: TimeInterval = 1
    static var retryDelay: TimeInterval = 60
    static var launchDelay: TimeInterval = 30
    static let stallTurns = 3
    var center: CoordinatorCenter { CoordinatorCenter.shared }

    init(host: any CoordinatorSchedulerHost) { self.host = host }

    private var wanted: Set<UUID> = []           // coordinator chats to wake once they and a place are free
    private var checking: Set<UUID> = []
    private var flushing = false
    private var woken: Set<UUID> = []            // the coordinator chat's open turn is a wake
    private var quiet: [UUID: Int] = [:]         // woken turns in a row that changed nothing
    private var waitingBusy: [UUID: UUID] = [:]  // coordinator chat → its agent chat that found the project busy (another chat's end frees it)
    private var requests: [UUID: String] = [:]   // a needs-you line for the coordinator chat, put on its last turn when it is idle
    private var timers: [UUID: UUID] = [:]
    private var nudges: [UUID: String] = [:]     // the user's message to remind the coordinator of, at its next wake
    private var nudged: Set<UUID> = []           // the coordinator chat's open turn is that reminder

    private func coordinatorRoom(project: String) -> UUID? {
        host?.conversations.first { $0.coordinatorOf == project }?.id
    }
    private func ledger(_ room: UUID) -> (LedgerStore, Ledger)? {
        guard let host, let project = host.conversations.first(where: { $0.id == room })?.coordinatorOf else { return nil }
        let store = center.store(project: project)
        return store.load().map { (store, $0) }
    }

    func stop(_ room: UUID) {
        guard let host, let key = host.conversation(room).coordinatorOf else { return }
        if CoordinatorCenter.openRooms && center.store(project: key).load()?.steps.contains(where: { $0.state == .running }) != true { return }
        wanted.remove(room); timers[room] = nil; waitingBusy[room] = nil; nudges[room] = nil
        CoordinatorShip.cancel(key)
        // Like the Stop button: a stopped answer holds the queue, so a waiting message cannot unpause the plan at once.
        if host.runningRooms.contains(room) { host.stoppingRooms.insert(room) }
        center.chats?.stop(room: room)
        let store = center.store(project: key)
        guard let plan = (try? store.update { $0.paused = "Stopped by user" }) ?? center.ledgers[key] else { return }
        for step in plan.steps where step.state == .running {
            if let agent = step.room, let run = step.run, center.run(room: agent) == run { center.chats?.stop(room: agent) }
        }
    }

    // startTurn of a coordinator chat (main thread): the turn's brief from the ledger. A user's message is recorded, lets a
    // paused coordinator go on and starts the stall count again. The events shown are marked seen.
    func brief(room: UUID, question: String) -> String {
        guard let (store, _) = ledger(room) else {
            return "[Project coordinator]\nThis project has no coordinator plan yet. Answer the user; the project is read only for this turn."
        }
        let user = !CoordinatorBrief.isWake(question)
        if user { quiet[room] = 0; requests[room] = nil }
        var shown: Ledger?
        _ = try? store.update { l in
            if user {
                l.paused = nil
                l.events.append(LedgerEvent(kind: .user, text: String(question.prefix(300)), seen: true))
            }
            shown = l
            for i in l.events.indices { l.events[i].seen = true }
        }
        let root = host?.conversation(room).workspace?.project?.root
        return CoordinatorBrief.prompt(shown ?? store.load() ?? Ledger(project: "", room: room), ledgerFile: store.markdownURL.path,
                                       main: root.flatMap(Self.mainState))
    }

    // The main work tree as the coordinator must know it: clean, or what is left uncommitted there (someone's unfinished work
    // that a work tree from HEAD cannot see, and that makes merge and ship refuse).
    static func mainState(_ root: String) -> String? {
        guard let status = try? ProjectProcess.git(["status", "--porcelain", "--untracked-files=normal"], root: root) else { return nil }
        let lines = status.split(whereSeparator: \.isNewline).map(String.init)
        if lines.isEmpty { return "clean" }
        let staged = lines.filter { $0.first.map { $0 != " " && $0 != "?" } ?? false }.count
        let paths = lines.prefix(8).map { String($0.dropFirst(3)) }.joined(separator: ", ") + (lines.count > 8 ? ", …" : "")
        return "\(lines.count) uncommitted file(s), \(staged) staged: \(paths). Finish and commit them with a main step before merging or shipping."
    }

    // An agent's turn ended (CoordinatorCenter.onFinished, main thread, after its place is free).
    func agentFinished(_ ended: CoordinatorCenter.Running) {
        guard let host, let room = coordinatorRoom(project: ended.project), let (store, ledger) = ledger(room),
              let step = ledger.step(ended.step) else { return }
        let end = center.chats?.ended(room: ended.room) ?? .none
        let root = host.conversation(room).workspace?.project?.root
        guard step.run == ended.run, step.state == .running, checking.insert(ended.run).inserted else { return }
        if case .text = end, let root {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let check = try? AgentCheck.of(step, root: root)
                DispatchQueue.main.async {
                    self?.settle(ended, room: room, store: store, end: end, check: check)
                }
            }
        } else { settle(ended, room: room, store: store, end: end, check: nil) }
    }

    private func settle(_ ended: CoordinatorCenter.Running, room: UUID, store: LedgerStore,
                        end: CoordinatorTurnEnd, check: AgentCheck?) {
        checking.remove(ended.run)
        guard coordinatorRoom(project: ended.project) == room else { return }
        var outcome = CoordinatorCenter.Settled.ignored
        do { try store.update { l in outcome = try CoordinatorCenter.settle(&l, ended: ended, end: end, check: check) } } catch { return }
        switch outcome {
        case .ignored: return
        case .waitUsage: wakeAtReset(room)
        case .waitBusy: waitingBusy[room] = ended.room; schedule(room, after: Self.retryDelay)
        case .failed(let gaveUp):
            wake(room)   // first, so the needs-you line goes on the woken turn (the Inbox reads the chat's last turn)
            if gaveUp, let s = store.load()?.step(ended.step) {
                ask(room, L("\(s.id) '\(s.title)' \(Ledger.mostAttempts)번 실패: \(String((s.lastFailure ?? "").prefix(200))). 계획을 바꾸거나 직접 봐 주세요.",
                            "\(s.id) '\(s.title)' failed \(Ledger.mostAttempts) times: \(String((s.lastFailure ?? "").prefix(200))). Change the plan or look at it yourself."))
            }
        case .review, .stopped: wake(room)
        }
    }

    // A ship ended (CoordinatorCenter.onGate, main thread): the coordinator reads the gate event in its next turn.
    func gateEnded(project: String) {
        if let room = coordinatorRoom(project: project) { wake(room) }
    }

    // A run ended in any chat (RunScheduler.runFinished, main thread): a woken turn's stall count, a needs-you line waiting for
    // the chat to be idle, and the gathered wakes (a place may be free now; a busy project may be free).
    func afterRun(_ room: UUID) {
        guard let host else { return }
        // Blank rooms have their own wakes (OpenRooms): nothing of the ledger's (stall, reminder, needs-you) applies.
        if CoordinatorCenter.openRooms, host.conversations.first(where: { $0.id == room })?.coordinatorOf != nil {
            woken.remove(room); nudged.remove(room); nudges[room] = nil; requests[room] = nil; quiet[room] = 0
            return
        }
        let coordinatorChat = host.conversations.first(where: { $0.id == room })?.coordinatorOf != nil
        if coordinatorChat { recordTools(room) }
        let reminder = nudged.remove(room) != nil
        if woken.remove(room) != nil, let (store, ledger) = ledger(room) {
            let acted = center.takeActed(room: room)
            let running = ledger.steps.contains { $0.state == .running }
            let last = host.conversation(room).turns.last
            if let error = last?.error, ModelFailures.isOutOfUsage(.failed(error)) {
                wakeAtReset(room)   // the coordinator itself was out of usage: not a turn that moved nothing
            } else if reminder && !acted {
                // Agents may still run, but the user's message got no answer in the plan: the user must know.
                quiet[room] = 0
                let said = String((last?.final ?? "").replacingOccurrences(of: "\n", with: " ").prefix(200))
                ask(room, L("Coordinator가 메시지를 계획으로 옮기지 않았어요: ", "The coordinator did not turn your message into a plan: ")
                    + (said.isEmpty ? L("다시 보내 주세요.", "send it again.") : said))
            } else if acted || running {
                quiet[room] = 0
                if !running { askIfWaiting(room, ledger, said: last?.final) }
            } else {
                let count = (quiet[room] ?? 0) + 1
                quiet[room] = count
                if count < Self.stallTurns { askIfWaiting(room, ledger, said: last?.final) }
                if count >= Self.stallTurns {
                    quiet[room] = 0
                    _ = try? store.update { $0.paused = "no progress" }
                    ask(room, L("Coordinator가 \(Self.stallTurns)번 깨어났지만 계획이 바뀌지 않았어요. 메시지를 보내면 다시 이어서 해요.",
                                "The coordinator woke \(Self.stallTurns) times and changed nothing. Send a message to let it go on."))
                }
            }
        } else if coordinatorChat {
            // The user's turn: its changes do not count for a later wake. One that changed nothing is reminded once.
            let acted = center.takeActed(room: room)
            if !acted, CoordinatorCenter.enabled, let last = host.conversation(room).turns.last, !CoordinatorBrief.isWake(last.question),
               last.final?.isEmpty == false, last.error == nil, last.stoppedBy == nil {
                nudges[room] = last.question
                wanted.insert(room)
            }
        }
        if let text = requests[room], !host.runningRooms.contains(room), !wanted.contains(room) { putRequest(room, text) }
        // Another chat ended (not the agent that found the project busy, nor its coordinator): the writer may be done.
        for (coordinator, agent) in waitingBusy where room != agent && room != coordinator {
            waitingBusy[coordinator] = nil; wanted.insert(coordinator)
        }
        if !wanted.isEmpty { gather() }
    }

    // A woken turn after which no agent runs, with no ship, timer or busy wait for it: no event will wake it again. Unless
    // the plan is shipped (every step done or dropped and the last gate pushed), the user must answer.
    // A needs-you line already waiting (a second failure) is not replaced.
    private func askIfWaiting(_ room: UUID, _ ledger: Ledger, said final: String?) {
        guard requests[room] == nil, timers[room] == nil, waitingBusy[room] == nil, !wanted.contains(room), !CoordinatorShip.running(ledger.project) else { return }
        let finished = !ledger.steps.isEmpty && ledger.steps.allSatisfy { $0.state == .done || $0.state == .dropped }
            && ledger.events.last(where: { $0.kind == .gate })?.text.hasPrefix("shipped") == true
        guard !finished else { return }
        let said = String((final ?? "").replacingOccurrences(of: "\n", with: " ").prefix(200))
        ask(room, L("Coordinator가 기다리고 있어요: ", "The coordinator is waiting for you: ") + (said.isEmpty ? L("메시지를 보내면 이어서 해요.", "send a message to let it go on.") : said))
    }

    // The tools the turn's AI was offered and called, at the end of its record ("작업 기록"): a turn that did not plan shows
    // whether its tools were there.
    private func recordTools(_ room: UUID) {
        guard let host, CoordinatorCenter.enabled, let last = host.conversation(room).turns.indices.last else { return }
        let lines = center.takeTrace(room: room)
        let trace = lines.isEmpty ? [L("coordinator 도구: 이 답에서 한 번도 요청되지 않음", "coordinator tools: never asked for in this answer")] : lines
        host.changeTurn(room, last, save: true) { $0.projectLog = ($0.projectLog ?? []) + trace }
    }

    // A needs-you line on the coordinator chat's last turn, once no turn of it runs or is about to start.
    private func ask(_ room: UUID, _ text: String) {
        requests[room] = text
        if host?.runningRooms.contains(room) == false && !wanted.contains(room) { putRequest(room, text) }
    }
    private func putRequest(_ room: UUID, _ text: String) {
        guard let host, let last = host.conversation(room).turns.indices.last else { return }
        requests[room] = nil
        host.changeTurn(room, last, save: true) { $0.inputRequest = text }
    }

    // Wake a coordinator chat once it and a place are free; wakes asked for close together become one turn.
    func wake(_ room: UUID) { wanted.insert(room); gather() }
    private func gather() {
        guard !flushing else { return }
        flushing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.gatherDelay) { [weak self] in
            guard let self else { return }
            self.flushing = false
            for room in self.wanted { self.startWake(room) }
        }
    }

    private func startWake(_ room: UUID) {
        guard let host, CoordinatorCenter.enabled, !CoordinatorCenter.openRooms, host.conversations.contains(where: { $0.id == room }) else { wanted.remove(room); return }
        guard let (_, ledger) = ledger(room), ledger.room == room, ledger.paused == nil, ledger.pendingOperation == nil,
              !center.saveFailures.contains(ledger.project) else { wanted.remove(room); return }
        // Still answering: afterRun wakes it. No free place: afterRun of any chat, or the retry.
        if host.runningRooms.contains(room) || checking.contains(where: { run in ledger.steps.contains { $0.run == run } }) { return }
        guard host.hasWorkSlot else { schedule(room, after: Self.retryDelay); return }
        wanted.remove(room); timers[room] = nil; waitingBusy[room] = nil
        let news = ledger.events.filter { !$0.seen }.suffix(8).map { "\($0.kind.rawValue)\($0.step.map { " " + $0 } ?? ""): \($0.text.prefix(160))" }
        let reminder = nudges[room].map(CoordinatorBrief.nudge)
        let question = reminder.map { $0 + (news.isEmpty ? "" : "\nAlso: " + news.joined(separator: " · ")) }
            ?? CoordinatorBrief.wakeMark + " " + (news.isEmpty ? "Check the plan and go on." : news.joined(separator: " · "))
        if host.startTurn(room: room, question: question, mentioned: [], images: [], forced: .one, extra: "") != nil {
            schedule(room, after: Self.retryDelay)
            return
        }
        if reminder != nil { nudges[room] = nil; nudged.insert(room) }
        woken.insert(room)
        _ = center.takeActed(room: room)
    }

    private func schedule(_ room: UUID, after delay: TimeInterval) {
        let ticket = UUID()
        timers[room] = ticket
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.timers[room] == ticket else { return }
            self.timers[room] = nil
            self.wake(room)
        }
    }
    private func wakeAtReset(_ room: UUID) {
        guard let host else { return }
        let soon = Discussion.usableAgain(host.model.accounts.filter(\.isCloud), usage: host.model.latestUsage) ?? Date().addingTimeInterval(900)
        schedule(room, after: max(Self.retryDelay, soon.timeIntervalSinceNow + 5))
    }

    // After the app starts (and its chats load): each running step is still answering (registered again), ended while the app
    // was away (settled from its last answer) or lost (failed, not counted). Then its coordinator is woken once.
    func recoverAtLaunch(after delay: TimeInterval = launchDelay) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.recover() }
    }
    func recover() {
        guard let host, CoordinatorCenter.enabled, let chats = center.chats else { return }
        for chat in host.conversations {
            guard let project = chat.coordinatorOf, let (store, ledger) = ledger(chat.id) else { continue }
            guard ledger.room == chat.id else { continue }
            if let operation = ledger.pendingOperation {
                if !CoordinatorShip.running(project) {
                    ask(chat.id, L("중단된 작업이 있어요. Git 상태를 확인하세요.", "Check Git before resuming the interrupted operation.") + " " + operation)
                }
                continue
            }
            var changed = false
            for step in ledger.steps where step.state == .running {
                guard let run = step.run, let agent = step.room else { continue }
                if center.run(room: agent) == run { continue }
                let ended = CoordinatorCenter.Running(run: run, room: agent, step: step.id, project: project)
                let savedRun = host.conversation(agent).turns.last?.coordinatorRunID
                if savedRun != run && (savedRun != nil || step.tree != nil) {
                    _ = try? store.update {
                        guard $0.step(step.id)?.run == run else { return }
                        try CoordinatorCenter.lose(&$0, step: step.id)
                        $0.paused = "Check the interrupted agent's work before continuing."
                    }
                    changed = true
                    continue
                }
                if chats.isAnswering(room: agent) {
                    if center.register(run: run, room: agent, step: step.id, project: project) { host.noteCoordinatorRun(run, room: agent) }
                    continue
                }
                let legacy = step.tree == nil && savedRun == nil && (chats.lastAsked(room: agent) ?? .distantPast) >= (step.dispatchedAt ?? .distantFuture).addingTimeInterval(-1)
                if savedRun == run || legacy, case .text = chats.ended(room: agent) {
                    agentFinished(ended)
                    continue
                }
                _ = try? store.update { try CoordinatorCenter.lose(&$0, step: step.id) }
                changed = true
            }
            // Also what the app quit before the coordinator read: a report, a step in review, a usage or busy wait.
            if changed || ledger.events.contains(where: { !$0.seen }) || ledger.steps.contains(where: { $0.state == .review }) { wake(chat.id) }
        }
    }
}
