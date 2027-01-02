import Foundation
import AIWorkspace
import AIProjects

// What kind of turn this is and the run rules that follow from it, decided in one place (docs/COORDINATOR.md, stage 1).
// The turn's kind is still read from the chat's state, once per turn (RunFacts.collect); nothing passes it along.
enum TurnOrigin: Equatable { case user, goalResume, todo, sub, coordinatorAgent(run: UUID), coordinator, seat(run: UUID) }

// The raw facts the rules read: plain values, so every combination can be compared with the old rules (testRunPolicyMatchesLegacy).
struct RunFacts: Equatable {
    var isDocuments = false, isFolderless = false, noPush = false, isTodoPiece = false
    var todoRunning = false                  // a TODO of this chat is running
    var sub = false, part = false            // a sub-room's chat; its part was found in its split
    var delegateEnabled = false, delegateHost = false
    var pickedLocal = false, reviewersEmpty = true
    var goalResume = false                   // the app continues the chat's goal (ChatGoal.isResume)
    var meeting = false, todoAny = false     // a meeting's chat; any TODO (any state) has this chat as its room
    var coordinatorRun: UUID?                // the coordinator's run this chat's turn does (CoordinatorCenter)
    var coordinatorChat = false              // the project's coordinator chat itself
    var seatRun: UUID?                       // a blank room's agent works on its order (SeatRuns)
    var agentRoom = false                    // a coordinator's agent chat (it never asks the user itself)

    static func runningTodo(_ room: UUID) -> TodoItem? {
        TodoStore.shared.current.items.first { $0.room == room && $0.state == .running }
    }

    // The one place the facts are read. startTurn has no project run yet (`run` nil, no pick, no reviewers);
    // ProjectSoloRun reads them again with its run.
    static func collect(chat: Conversation, room: UUID, question: String, project: ProjectBinding? = nil, run: ProjectRun? = nil,
                        pickedLocal: Bool = false, reviewersEmpty: Bool = true) -> RunFacts {
        var f = RunFacts()
        f.isDocuments = project?.isDocuments == true; f.isFolderless = project?.isFolderless == true
        f.noPush = run?.noPush == true; f.isTodoPiece = run?.isTodoPiece == true
        let todos = TodoStore.shared.current.items
        f.todoRunning = todos.contains { $0.room == room && $0.state == .running }
        f.todoAny = todos.contains { $0.room == room }
        if let link = chat.subOf {
            f.sub = true
            f.part = SplitStore.shared.split(link.room, link.split)?.parts.contains { $0.n == link.n } == true
        }
        f.delegateEnabled = DelegateLink.enabled; f.delegateHost = DelegateLink.shared.host != nil
        f.pickedLocal = pickedLocal; f.reviewersEmpty = reviewersEmpty
        f.goalResume = ChatGoal.isResume(question)
        f.meeting = chat.meetingOf != nil
        f.coordinatorRun = CoordinatorCenter.shared.run(room: room)
        f.seatRun = chat.seatOf == nil ? nil : SeatRuns.shared.run(seat: room)?.id
        f.agentRoom = chat.coordinatorAgent != nil || chat.seatOf != nil
        // Off, a coordinator chat answers like any project chat (the switch off is the app as before).
        f.coordinatorChat = chat.coordinatorOf != nil && chat.workspace?.project != nil && CoordinatorCenter.enabled
        return f
    }
}

struct RunPolicy: Equatable {
    enum Note: Equatable { case none, sub, delegate, coordinatorAgent }
    var origin: TurnOrigin
    // Work the app started (today a TODO's run): no steering, no busy holder, no waiting for the project, no automatic
    // review, meeting or judged route, and a busy project fails the turn instead of answering read only.
    var appWork: Bool
    var deferPush: Bool          // the turn's one push at its end
    var registerSub: Bool        // a sub-room's run (DelegateLink)
    var goalOn: Bool             // goal_set/goal_update
    var todoLookup: Bool         // the running TODO's checklist becomes the goal
    var reviewBase: Bool         // a snapshot for the members' review
    var offersRequest: Bool      // the answer may leave a needs-you request
    var note: Note

    static func make(_ f: RunFacts) -> RunPolicy {
        // A blank room's agent does what its order says and nothing by itself: no push at the end, goal, split, review or question.
        if let seat = f.seatRun {
            return RunPolicy(origin: .seat(run: seat), appWork: true, deferPush: false, registerSub: false, goalOn: false, todoLookup: false,
                             reviewBase: false, offersRequest: false, note: .none)
        }
        // The coordinator chat stays quick and dispatches work to rooms: no auto-push, goal, sub-rooms or automatic review.
        if f.coordinatorChat {
            return RunPolicy(origin: .coordinator, appWork: false, deferPush: false, registerSub: false, goalOn: false, todoLookup: false,
                             reviewBase: false, offersRequest: !f.meeting && !f.sub && !f.todoAny && !f.agentRoom, note: .none)
        }
        let origin: TurnOrigin = f.coordinatorRun.map { .coordinatorAgent(run: $0) }
            ?? (f.sub ? .sub : f.todoRunning ? .todo : f.goalResume ? .goalResume : .user)
        // A coordinator's agent commits only: the coordinator plans, asks the user and ships (push gate) itself.
        if f.coordinatorRun != nil && !f.coordinatorChat {
            return RunPolicy(origin: origin, appWork: true, deferPush: false, registerSub: false, goalOn: false, todoLookup: false,
                             reviewBase: !f.reviewersEmpty, offersRequest: false, note: .coordinatorAgent)
        }
        let deferPush = !f.isDocuments && !f.isFolderless && !f.noPush
        let goalOn = !f.sub && !f.pickedLocal
        let note: Note = f.part ? .sub : !f.sub && !f.isTodoPiece && deferPush && f.delegateEnabled && f.delegateHost ? .delegate : .none
        return RunPolicy(origin: origin, appWork: f.todoRunning, deferPush: deferPush, registerSub: f.sub, goalOn: goalOn,
                         todoLookup: goalOn && f.todoRunning, reviewBase: !f.reviewersEmpty && !f.noPush,
                         offersRequest: !f.meeting && !f.sub && !f.todoAny && !f.agentRoom, note: note)
    }
}
