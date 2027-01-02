import Foundation
import AIChatRecords
import AILocalization
import AIProjects
import AIRuntime

// Which answers run (docs/AICHAT_INTERNAL_PLAN.md 6, E4d): the workers, what each running chat's answer can still read
// (steers), the queue and what happens when a run ends. Only the host Discussion has one (`scheduler`, made on first use);
// a worker's calls go to its host as before. `runningRooms`, `stoppingRooms` and `hasWorkSlot` stay on Discussion (public,
// the window and the app observe them); the scheduler reaches them and the rest of the chat through `RunSchedulerHost`.
protocol RunSchedulerHost: RunHost {
    var conversations: [Conversation] { get }
    var currentID: UUID { get }
    var runningRooms: Set<UUID> { get set }
    var stoppingRooms: Set<UUID> { get set }
    var hasWorkSlot: Bool { get }
    var attachmentError: String? { get set }
    var steering: [UUID: [(message: QueuedMessage, text: String)]] { get set }   // the message box shows it
    // A new worker for `room` (Discussion(workerFor:)); only RunScheduler.makeWorker calls it.
    func workerCopy(room: UUID) -> Discussion
    func prepare(_ message: QueuedMessage, room: UUID, forced: Bool) -> PendingInputs.Ready
    func sendToTodo(_ ready: PendingInputs.Ready, room: UUID) -> Discussion.TodoSend
    func startMessage(room id: UUID, question: String, mentioned: [String], images: [ChatImage], forced: RouteChoice?, extra: String, replyTo: AnswerReply?, wake: Bool) -> String?
    func selectImageLeader(room: UUID)
    // A run ended: the goal, hidden meetings, unread mark, splits and job wakes (each where it lives now).
    var goals: GoalScheduler { get }   // the chats' goals (GoalScheduler.swift)
    func publishFinishedRoom(_ room: UUID)
    func noteFinished(_ room: UUID, stopped: Bool)
    var splits: SplitScheduler { get }   // sub-rooms (SplitScheduler.swift)
    var coordinators: CoordinatorScheduler { get }   // project coordinators' wakes (CoordinatorScheduler.swift)
    var openRooms: OpenRooms { get }   // blank rooms (OpenRooms.swift)
    func drainJobWakes(after room: UUID, paused: Bool)
}

final class RunScheduler {
    private weak var host: (any RunSchedulerHost)?   // weak, as in the other two schedulers: a block that holds one can outlive the host
    // One entry per answer. Removing it also retires its channel and "Send now" flag.
    private struct ActiveRun {
        let worker: Discussion
        var sendNext = false
        var seatRun: UUID?          // a blank room's agent turn: told to OpenRooms when it ends
        var coordinatorRun: UUID?   // a coordinator's agent turn (RunPolicy): told to CoordinatorCenter when it ends
    }
    private var active: [UUID: ActiveRun] = [:]

    init(host: any RunSchedulerHost) { self.host = host }

    // A worker for one message in `room` (every worker is made here); `register` or `registerWorker` gives it a place.
    // Only the host calls it (startTurn, the direct picture, a meeting on the host), so it is alive: a gone host is a bug.
    func makeWorker(room: UUID) -> Discussion {
        guard let host else { preconditionFailure("RunScheduler.makeWorker without its host") }
        return host.workerCopy(room: room)
    }

    // Both text and image runs use the same registration and fallback completion.
    // Only this scheduler needs the concrete worker. A run gets the operations of AnswerHost.
    @discardableResult
    func launch(_ context: TurnContext, room: UUID, index: Int, run: @escaping (any AnswerHost) -> Void) -> Discussion {
        precondition(Thread.isMainThread && context.room == room)
        let worker = makeWorker(room: room)
        worker.turn = context
        register(worker, room: room)
        worker.runAnswer(context, room, index, run)
        return worker
    }

    // `room` answers on `worker` now (startTurn and the direct picture, which checked the free place themselves).
    func register(_ worker: Discussion, room id: UUID) {
        guard let host else { return }
        active[id] = ActiveRun(worker: worker)
        host.runningRooms.insert(id)
        host.stoppingRooms.remove(id)
    }

    // Takes one of the `maxRunning` slots for `worker` (main thread), enforcing the same `hasWorkSlot` cap as `startTurn`.
    func registerWorker(_ worker: Discussion, for room: UUID) -> Bool {
        precondition(Thread.isMainThread)
        guard let host, host.hasWorkSlot, !host.runningRooms.contains(room) else { return false }
        register(worker, room: room)
        return true
    }

    // startTurn, right after launch on the main thread: this room's answer is the coordinator's run `run`.
    func noteCoordinatorRun(_ run: UUID, room: UUID) { active[room]?.coordinatorRun = run }

    func noteSeatRun(_ run: UUID, room: UUID) { active[room]?.seatRun = run }

    // The channel a plain chat's answer reads messages from while it runs (enqueue offers them).
    func steerChannel(room id: UUID, index: Int) -> SteerChannel {
        let channel = SteerChannel()
        channel.onRead = { [weak self] text in self?.steerRead(text, room: id, index: index) }
        return channel
    }

    func steeringChannel(for room: UUID) -> SteerChannel? { active[room]?.worker.turn.steer }

    // The stop button of the chat that is answering now (create_project waits on it).
    func runToken(_ room: UUID) -> DebateCancellation? { active[room]?.worker.turn.cancellation }
    // The app is quitting: every worker's answer stops.
    func cancelAll() { for run in active.values { run.worker.turn.cancellation?.cancel() } }
    // A delayed shortcut from an old grant must never stop the next answer in that room.
    func stop(_ room: UUID, sendNext: Bool = false, expected: Discussion? = nil) -> String? {
        guard let host, host.runningRooms.contains(room) else { return nil }
        if let expected, active[room]?.worker !== expected { return nil }
        guard let token = runToken(room) else { return L("이 답은 멈출 수 없어요.", "This answer cannot be stopped.") }
        if !sendNext, CoordinatorCenter.enabled { host.coordinators.stop(room); host.openRooms.stopAll(coordinator: room) }
        active[room]?.sendNext = sendNext
        host.stoppingRooms.insert(room)
        token.cancel()
        return nil
    }

    // Only the worker that owns this slot may release it.
    func runFinished(_ room: UUID, worker: Discussion) {
        guard let host, let run = active[room], run.worker === worker else { return }
        let stopped = host.stoppingRooms.contains(room)
        let cancelled = worker.turn.cancellation?.isCancelled == true   // also a TODO's stop, which marks no stopping
        // Who stopped it, kept with the turn (an unexplained stop was a guess before): the user, or the app (a TODO's stop).
        if stopped || cancelled {
            host.change(room, save: true) { c in
                guard let i = c.turns.indices.last else { return }
                if c.turns[i].stoppedBy == nil { c.turns[i].stoppedBy = stopped ? "user" : "app" }
                // Solo preserves streamed text as a final on cancellation. Keep the draft, but a final would
                // tell OpenRooms that the interrupted summary delivered its results.
                if run.sendNext, c.coordinatorOf != nil, let text = c.turns[i].final {
                    let speaker = c.turns[i].finalBy ?? c.displayTitle()
                    c.turns[i].entries.append(ChatTurn.Entry(round: 1, speaker: speaker, text: text, failed: false))
                    c.turns[i].final = nil
                }
            }
        }
        // Send now interrupts the answer but keeps the queue and the goal moving.
        let pause = stopped && !run.sendNext
        host.goals.afterRun(room, stopped: pause)
        host.runningRooms.remove(room)
        host.stoppingRooms.remove(room)
        active[room] = nil
        host.model.onAccountsChange?()   // refresh the usage numbers after the answer
        host.publishFinishedRoom(room)
        host.noteFinished(room, stopped: stopped)
        // After its place is free (the coordinator may hand out the next step at once) and before the queue takes it:
        // a coordinator's agent turn ended. CoordinatorCenter passes it on only for the run it registered, once.
        if let coordinated = run.coordinatorRun { CoordinatorCenter.shared.finished(room: room, run: coordinated) }
        host.coordinators.afterRun(room)
        // Retire the old brief before flushQueue starts a new turn and replaces its shown results.
        if run.seatRun == nil { host.openRooms.chatEnded(room, restarting: run.sendNext) }
        // A seat's unread messages go back to its queue before seatEnded continues the same order.
        restoreQueue(room, run: run, paused: pause || run.seatRun != nil)
        if let seat = run.seatRun { host.openRooms.seatEnded(room, run: seat) }
        host.splits.splitTurnEnded(room, stopped: stopped || cancelled)
        host.drainJobWakes(after: room, paused: pause)
    }

    // An answer ended (main thread, right after its chat left runningRooms): what it did not read goes back to the front
    // of the queue, and the queue starts the next turn here, in the same main-thread block, so no other chat takes the free
    // place in between. After Stop the queue waits (shown in the message box) unless "Send now" stopped it.
    private func restoreQueue(_ room: UUID, run: ActiveRun, paused: Bool) {
        guard let host else { return }
        if let channel = run.worker.turn.steer {
            var left = channel.close()
            let back = (host.steering[room] ?? []).filter { pair in
                guard let i = left.firstIndex(of: pair.text) else { return false }
                left.remove(at: i); return true
            }.map(\.message)
            if !back.isEmpty { host.change(room, save: true) { $0.queued = back + ($0.queued ?? []) } }
        }
        host.steering[room] = nil
        if paused { return }
        if let reason = flushQueue(room), room == host.currentID { host.attachmentError = reason }
    }

    // Sent while the chat answers: into the running answer when nothing waits before it and it picks no way of its own,
    // else at the end of the queue.
    func enqueue(_ message: QueuedMessage, room: UUID) {
        guard let host else { return }
        if message.replyTo != nil || host.conversation(room).queued?.contains(where: { $0.replyTo != nil }) == true {
            host.change(room, save: true) { $0.queued = ($0.queued ?? []) + [message] }
            return
        }
        // The open-rooms coordinator first tries the running turn (Claude after a tool, Codex turn/steer): the AI can hand
        // its long work to a room and answer at once. Only when the turn cannot take it now: the message is queued first
        // (cancellation cannot lose it) and the turn stops, so a fresh brief starts. An explicit Stop already in progress
        // still holds the queue and stops the orders.
        let coordinator = CoordinatorCenter.openRooms && host.conversation(room).coordinatorOf != nil
        let ready = host.prepare(message, room: room, forced: false)
        if (host.conversation(room).queued ?? []).isEmpty, !ready.ownWay, ready.images.isEmpty, !(coordinator && host.stoppingRooms.contains(room)),
           let channel = steeringChannel(for: room) {
            let text = PendingInputs.steerText(ready.question)
            if channel.offer(text, immediate: coordinator) { host.steering[room, default: []].append((message, text)); return }
        }
        host.change(room, save: true) { $0.queued = ($0.queued ?? []) + [message] }
        if coordinator, !host.stoppingRooms.contains(room) { _ = stop(room, sendNext: true) }
    }

    // Said to a blank room's agent while it works (OpenRooms.tell): into the running answer when it can read it (true), else
    // kept in its queue, which OpenRooms gives it when the answer ends.
    func tell(_ text: String, room: UUID) -> Bool {
        guard let host else { return false }
        let message = QueuedMessage(text: text)
        if (host.conversation(room).queued ?? []).isEmpty, let channel = steeringChannel(for: room), channel.offer(text) {
            host.steering[room, default: []].append((message, text)); return true
        }
        host.change(room, save: true) { $0.queued = ($0.queued ?? []) + [message] }
        return false
    }

    // The running answer read a message (background thread): it belongs to that turn now.
    // The block holds the host itself (as it did before), so the message still lands in its turn.
    private func steerRead(_ text: String, room: UUID, index: Int) {
        guard let host else { return }
        DispatchQueue.main.async {
            guard let i = host.steering[room]?.firstIndex(where: { $0.text == text }), let pair = host.steering[room]?.remove(at: i) else { return }
            let question = host.prepare(pair.message, room: room, forced: false).question
            host.changeTurn(room, index, save: true) { $0.followUps = ($0.followUps ?? []) + [question] }
        }
    }

    // Starts the next batch of a chat's queue. Returns why nothing started (the queue stays), nil when it started or was empty.
    @discardableResult
    func flushQueue(_ room: UUID) -> String? {
        guard let host, !host.runningRooms.contains(room), let queue = host.conversations.first(where: { $0.id == room })?.queued, !queue.isEmpty else { return nil }
        let ready = queue.map { host.prepare($0, room: room, forced: false) }
        let batch = Array(ready.prefix(PendingInputs.batchSize(ready)))
        let sent = Set(queue.prefix(batch.count).map(\.id))
        let questions = batch.map(\.question).filter { !$0.isEmpty }
        let merged = PendingInputs.merged(questions.isEmpty ? [L("첨부한 이미지를 설명해줘.", "Describe the attached images.")] : questions)
        // Pictures added while answering could not switch the leader then (addImage).
        if batch.contains(where: { !$0.images.isEmpty }) { host.selectImageLeader(room: room) }
        var note: String?
        switch host.sendToTodo(.init(question: merged, mentioned: batch[0].mentioned, picked: batch[0].picked, images: batch.flatMap(\.images), replyTo: batch[0].replyTo), room: room) {
        case .failed(let reason): return reason
        case .sent(let why): note = why
        case .notTodo:
            if let reason = host.startMessage(room: room, question: merged, mentioned: batch[0].mentioned, images: batch.flatMap(\.images), forced: batch[0].picked, extra: "", replyTo: batch[0].replyTo, wake: false) { return reason }
        }
        host.change(room, save: true) { c in
            c.queued = (c.queued ?? []).filter { !sent.contains($0.id) }
            if c.queued?.isEmpty == true { c.queued = nil }
        }
        return note
    }

    // A work answer takes the project's lock (startTurn's work and @ routes, once the route is known). Only the chat's goal
    // waits while another chat or TODO holds the project (the chat says so) and starts when it is free; nil: stopped while
    // waiting. `wait` false (any other work, a TODO's own run): the busy error as before.
    // `holder`: who holds the project, named in the status while it waits. `turn`: the answer's values (its folders).
    static var lockWaitStep: TimeInterval = 1
    static func acquireWaiting(_ turn: TurnContext, _ id: UUID, _ index: Int, wait: Bool, holder: String = "", cancellation: DebateCancellation,
                               host: any RunHost) throws -> (locks: [String], waited: Bool)? {
        var waited = false
        while true {
            if wait && cancellation.isCancelled { return nil }
            do { return (try ProjectWork.acquire(turn.workspace), waited) }
            catch let error where wait && ProjectWork.isBusy(error.localizedDescription) {
                if cancellation.isCancelled { return nil }
                if !waited {
                    waited = true
                    host.changeTurn(id, index) {
                        $0.status = holder.isEmpty
                            ? L("다른 작업이 이 프로젝트를 쓰는 중이라 목표가 기다리는 중이에요. 끝나면 자동으로 시작해요. 멈추려면 중지를 누르세요.",
                                "Another job is using this project, so the goal waits. It starts by itself when that ends; press Stop to stop it.")
                            : L("\(holder)이(가) 이 프로젝트를 쓰는 중이라 목표가 기다리는 중이에요. 끝나면 자동으로 시작해요. 멈추려면 중지를 누르세요.",
                                "\(holder) is using this project, so the goal waits. It starts by itself when that ends; press Stop to stop it.")
                        $0.lastActivityAt = Date()
                    }
                }
                Thread.sleep(forTimeInterval: lockWaitStep)
            }
        }
    }
}
