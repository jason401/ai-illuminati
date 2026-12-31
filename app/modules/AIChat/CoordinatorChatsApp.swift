import Foundation
import AIAccounts
import AIChatRecords
import AILocalization
import AIRuntime
import AIWorkspace
import AIProjects

// The chats a project coordinator works through (AIProjects' CoordinatorChats, docs/COORDINATOR.md): its agent chats are
// project chats folded under the coordinator chat; an agent's turn is a plain work turn the policy marks as the coordinator's
// (RunPolicy .coordinatorAgent: commit only, no push, goal, sub-rooms or needs-you). The turn's end reaches the coordinator
// from RunScheduler.runFinished, once its place is free. Not an extension of Discussion: it holds the host weakly.
final class CoordinatorChatsApp: CoordinatorChats {
    weak var host: Discussion?
    private static var linked: CoordinatorChatsApp?

    init(host: Discussion) { self.host = host }

    // The host chat list links it once it has loaded (Discussion.linkChatTools).
    static func link(_ host: Discussion) {
        let app = CoordinatorChatsApp(host: host)
        linked = app
        CoordinatorCenter.shared.chats = app
    }

    // Two answering places stay for the user's own chats (a TODO keeps one: Todo.swift).
    static let keptForChats = 2
    var freeAgentSlots: Int {
        guard let host else { return 0 }
        return max(0, host.maxAnswering - host.runningRooms.count - Self.keptForChats)
    }

    func agentRoom(project: ProjectBinding, title: String, coordinator: UUID, step: String, lock: EnterpriseLock?) -> UUID {
        guard let host else { preconditionFailure("CoordinatorChatsApp without its host") }
        let room = host.addProjectChat(project, title: title, open: false, lock: lock)
        // Attached like a sub-room (meetingOf): listed under the coordinator chat, read only for the user, deleted with it;
        // full auto as the coordinator chat, so its commands need no card when the coordinator's do not.
        let fullAuto = host.conversations.first { $0.id == coordinator }?.workspace?.fullAuto
        host.change(room, save: true) { c in
            c.coordinatorAgent = CoordinatorAgentLink(room: coordinator, step: step)
            c.meetingOf = MeetingLink(room: coordinator, turn: host.conversation(coordinator).turns.last?.id ?? UUID())
            c.workspace?.fullAuto = fullAuto
        }
        return room
    }

    // Like a sub-room's chat (SplitScheduler.openSubRoom): it writes only the step's work tree, the main repository is read
    // only, and the tree belongs to the coordinator's project (same id, so the same groupKey).
    func attach(room: UUID, tree: ProjectBinding, project: ProjectBinding) -> Bool {
        guard let host, exists(room: room), tree.root != project.root, tree.common == project.common else { return false }
        var working = tree
        working.id = project.id
        let roots = [WorkspaceRoot(path: tree.root, directory: true, writable: true), WorkspaceRoot(path: project.root, directory: true)]
        let current = host.conversation(room).workspace
        guard current?.project?.root != working.root || current?.roots != roots else { return true }
        host.change(room, save: true) { c in
            if c.workspace == nil { c.workspace = WorkspaceBinding(roots: roots, project: working) }
            else { c.workspace?.roots = roots; c.workspace?.project = working }
        }
        return true
    }

    // A main step's agent writes the main work tree itself; its work turn takes the project's lock, so another chat writing
    // the project makes it wait (busy: planned again, not counted).
    func attachMain(room: UUID, project: ProjectBinding) -> Bool {
        guard let host, exists(room: room), !project.isFolderless else { return false }
        let roots = [WorkspaceRoot(path: project.root, directory: true, writable: true)]
        let current = host.conversation(room).workspace
        guard current?.project?.root != project.root || current?.roots != roots else { return true }
        host.change(room, save: true) { c in
            if c.workspace == nil { c.workspace = WorkspaceBinding(roots: roots, project: project) }
            else { c.workspace?.roots = roots; c.workspace?.project = project }
        }
        return true
    }

    func dispatch(room: UUID, run: UUID, brief: String, review: Bool) -> String? {
        guard let host, host.conversations.contains(where: { $0.id == room }) else { return L("에이전트 대화를 찾지 못했어요.", "The agent chat is gone.") }
        let chat = host.conversation(room)
        guard let project = chat.workspace?.project, let link = chat.coordinatorAgent else {
            return L("프로젝트에 연결된 에이전트 대화가 아니에요.", "Not an agent chat of a project.")
        }
        // A room that still answers or already does a run keeps it: its end must still reach the coordinator.
        if host.runningRooms.contains(room) || CoordinatorCenter.shared.run(room: room) != nil {
            return L("이 에이전트 대화는 아직 답하는 중이에요.", "This agent chat is still answering.")
        }
        // The lead and reviewer the same way a TODO's crew is picked (usage, lock, automatic picks).
        let lock = host.lock(of: room)
        guard let crew = host.crew(lock: lock, allowed: [], local: false) else { return host.noCrew([], lock: lock) }
        // Full auto as the coordinator chat is now (the user may have turned it off since this agent chat was made).
        let fullAuto = host.conversations.first { $0.id == link.room }?.workspace?.fullAuto
        if chat.workspace?.fullAuto != fullAuto { host.change(room, save: true) { $0.workspace?.fullAuto = fullAuto } }
        let members = [crew.lead.id] + (review ? crew.reviewer.map { [$0.id] } ?? [] : [])
        host.setCrew(room: room, members: members, lead: crew.lead.id)
        // The coordinator's project, also when the agent works in a work tree of it.
        let key = host.conversations.first { $0.id == link.room }?.coordinatorOf ?? project.groupKey
        guard CoordinatorCenter.shared.register(run: run, room: room, step: link.step, project: key) else {
            return L("이 에이전트 대화는 아직 답하는 중이에요.", "This agent chat is still answering.")
        }
        if let reason = host.startTurn(room: room, question: brief, forced: .work, extra: CoordinatorBrief.agentNote) {
            CoordinatorCenter.shared.cancel(room: room, run: run)
            return reason
        }
        return nil
    }

    func ended(room: UUID) -> CoordinatorTurnEnd {
        guard let host, host.conversations.contains(where: { $0.id == room }), let turn = host.conversation(room).turns.last else { return .none }
        if let by = turn.stoppedBy { return .stopped(byUser: by == "user") }
        if let error = turn.error, !error.isEmpty {
            if ProjectWork.isBusy(error) { return .busy }
            if ModelFailures.isOutOfUsage(.failed(error)) { return .usageLimit }
            return .error(error)
        }
        if let final = turn.final, !final.isEmpty { return .text(final) }
        return .error(L("답이 없어요.", "No answer."))
    }

    func isAnswering(room: UUID) -> Bool { host?.runningRooms.contains(room) == true }
    func stop(room: UUID) { host?.runToken(room)?.cancel() }
    func exists(room: UUID) -> Bool { host?.conversations.contains { $0.id == room } == true }
    func lastAsked(room: UUID) -> Date? {
        guard let host, exists(room: room) else { return nil }
        return host.conversation(room).turns.last?.askedAt
    }
    func coordinator(room: UUID) -> CoordinatorRoom? {
        guard let host, exists(room: room) else { return nil }
        let chat = host.conversation(room)
        guard let project = chat.workspace?.project, chat.coordinatorOf == project.groupKey,
              !host.stoppingRooms.contains(room), !host.store.unsaved.contains(room) else { return nil }
        let open = chat.turns.last.flatMap { $0.answeredAt == nil ? $0 : nil }
        let userStarted = open.map { !CoordinatorBrief.isWake($0.question) || CoordinatorBrief.isNudge($0.question) } ?? false
        return CoordinatorRoom(project: project, openTurn: open?.id, userStarted: userStarted,
                               lock: chat.enterpriseLock, fullAuto: chat.workspace?.isFullAuto == true)
    }
}
