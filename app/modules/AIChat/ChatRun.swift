import Foundation
import AILocalization
import AIAccounts
import AIChatRecords
import AIRuntime
import AIWorkspace
import AIProjects

// How one answer runs (layer 2, execution; docs/AICHAT_INTERNAL_PLAN.md 7, E5). A way of answering is a value: it
// gets the answer's values (TurnContext) and a narrow host, never the whole Discussion. The common ChatRun gets `RunHost`;
// SoloRun (Solo.swift) is a value of its own that gets `SoloHost`. `startTurn` keeps choosing the way and hands it to its worker.
protocol ChatRun {
    func run(_ turn: TurnContext, question: String, history: [ChatTurn], rules: String, host: RunHost)
}

// What a run may do to its chat: only what several kinds of run use (docs/AICHAT_INTERNAL_PLAN.md 7.2, 8-5 table). The worker
// Discussion is the host. A line only one kind uses goes to that role's host (`SoloHost`), a pure calculation is a static
// function, and a helper only one run uses is a method of that run. No size cap (user decision 2026-12-29).
protocol RunHost: AnyObject {
    var model: any ChatSettings { get }
    func conversation(_ room: UUID) -> Conversation
    func label(_ account: Account) -> String
    func soloBinding(_ room: UUID) -> WorkspaceBinding
    func change(_ id: UUID, save: Bool, _ edit: @escaping (inout Conversation) -> Void)
    func changeTurn(_ id: UUID, _ index: Int, save: Bool, _ edit: @escaping (inout ChatTurn) -> Void)
    func collectPictures(_ turn: TurnContext, _ text: String, account: Account, since: Date, id: UUID, index: Int?,
                         cancellation: DebateCancellation?, ran: AnswerModel?) -> Pictures.Harvest
    func finish(_ turn: TurnContext, _ id: UUID, _ index: Int, error: String?)
    // DebateRun and VoteRun (meetings through DebateRun): one model call of the chat with its
    // Enterprise check, model picks and sessions (Attachments.swift); the pictures a speaker made, shown to every later
    // speaker of the answer; how an AI makes pictures in this chat (its picture makers and this Mac's picture model).
    func requestDebate(_ turn: TurnContext, _ account: Account, _ prompt: String, _ timeout: TimeInterval, _ token: DebateCancellation,
                       hard: Bool, web: Bool, fresh: String?, workspace: WorkspaceBinding?, screen: ChatApp.ScreenAnswer?,
                       steering: SteerChannel?, progress: ((AnswerProgress) -> Void)?) -> Result<String, ModelFailure>
    func sharePictures(_ turn: TurnContext, _ images: [ChatImage], by speaker: String)
    func pictureRule(_ account: Account, chat id: UUID?) -> String
    // CollaborationRun calls the model itself (its own call kind):
    // the chat's Enterprise gate before each call, and the session line a collaboration session writes under the toolbar
    // (a call, so a run never sets the screen's state itself).
    func permits(_ account: Account, room: UUID) -> Bool
    func noteSession(_ text: String)
}

// What only SoloRun (one AI, the AIs called with @, a linked project's work) may do. Only SoloRun takes it (and the values it
// starts: ProjectSoloRun for a linked project, OpinionDigest for several views), so the team runs (Debate, Vote, Collaboration,
// Meeting, HeldMeeting) cannot reach these names. What the instruction and a local model's short prompt read from the chat
// (folders, members and picks, Spaces, memory, ask_ai) is one value, SoloPrompt.Input; the reply so far as it is written,
// agent records, a Mac control grant's Stop, ask_ai outcomes and the Space card belong to the host's chat; the lock as saved
// now (a chat that is gone is locked to nobody).
protocol SoloHost: RunHost {
    func changeWriting(_ id: UUID, _ index: Int, _ edit: @escaping (inout ChatTurn) -> Void)
    // ask_ai (and the reviewers' session) beside the answer, opened by SoloRun before it starts; `finish` closes it (Peer.swift).
    func beginPeer(_ turn: TurnContext, id: UUID, index: Int, question: String, reviewers: [String], binding: WorkspaceBinding,
                   cancellation: DebateCancellation) -> PeerLink.Session?
    // ProjectSoloRun: the chat as the host keeps it now (read on the main thread; the goal), the chat's own model and thinking for
    // a call, whether a project memory note may name the worker, the members' review of the changes (after the answer, or asked
    // with request_review during it) and its card. OpinionDigest: one read-only call beside the other answers (ask_ai's call).
    func savedConversation(_ id: UUID) -> Conversation?
    func chatPicks(_ account: Account, room: UUID) -> (model: String?, effort: String?)
    func projectWorkMemoryScope(room: UUID, project: String, _ allowed: (EnterpriseLock?) -> Bool) -> Bool
    func reviewAfterAnswer(_ turn: TurnContext, id: UUID, index: Int, worker: Account, reviewers: [String],
                           binding: WorkspaceBinding, root: String, start: ProjectSnapshot, question: String,
                           reply: String, token: DebateCancellation, step: (String, WorkStep.Status) -> Void) -> ReviewFindings?
    func requestedReview(_ turn: TurnContext, _ state: ReviewRequest, id: UUID, index: Int, worker: Account, reviewers: [String], binding: WorkspaceBinding,
                         root: String, start: ProjectSnapshot, question: String, summary: String, token: DebateCancellation,
                         step: @escaping (String, WorkStep.Status) -> Void) -> String
    func markReview(_ turn: TurnContext, id: UUID, index: Int, _ findings: ReviewFindings, counts: (taken: Int, left: Int)?)
    func peerAnswer(_ turn: TurnContext, _ peer: Account, prompt: String, view: WorkspaceBinding, room: UUID, timeout: TimeInterval,
                    token: DebateCancellation, ran: AnswerModel) -> Result<String, ModelFailure>
    func promptInput(_ account: Account, chat id: UUID?, spaceRule: Bool) -> SoloPrompt.Input
    func agentProgress(_ event: AgentProgress, room: UUID, index: Int)
    func screenAnswer(_ account: Account, room: UUID, index: Int) -> ChatApp.ScreenAnswer
    func notePeerOutcome(_ turn: TurnContext, _ account: Account, reply: String)
    func deliverSpaceBuild(_ turn: TurnContext, _ reply: String, room: UUID, turn index: Int, cancellation: DebateCancellation?)
    func lock(of room: UUID) -> EnterpriseLock?
}

// The defaults Discussion's own functions have (a protocol requirement cannot have them).
extension RunHost {
    func changeTurn(_ id: UUID, _ index: Int, _ edit: @escaping (inout ChatTurn) -> Void) { changeTurn(id, index, save: false, edit) }
    func finish(_ turn: TurnContext, _ id: UUID, _ index: Int) { finish(turn, id, index, error: nil) }
    func requestDebate(_ turn: TurnContext, _ account: Account, _ prompt: String, _ timeout: TimeInterval, _ token: DebateCancellation,
                       hard: Bool = false, web: Bool = false, progress: ((AnswerProgress) -> Void)? = nil) -> Result<String, ModelFailure> {
        requestDebate(turn, account, prompt, timeout, token, hard: hard, web: web, fresh: nil, workspace: nil, screen: nil, steering: nil, progress: progress)
    }
    func pictureRule(_ account: Account) -> String { pictureRule(account, chat: nil) }
}

// Dispatch needs route decisions in addition to the operations available to SoloRun.
// It does not own a chat window, the selected room, drafts, or a scheduler.
protocol AnswerHost: SoloHost {
    func routeJudgeFor(room: UUID, answerer: Account?) -> RouteJudge?
    func judgeName(_ judge: RouteJudge) -> String
    func decideRoute(question: String, history: [ChatTurn], offered: [RouteChoice], pick: () -> RouteJudge?, room: UUID,
                     picked: (RouteJudge?) -> Void, cancellation: DebateCancellation) -> (route: RouteChoice, by: String?)
}

struct AnswerRun {
    // A seat shares its writable folder with other seats. An exclusive writer (including review) makes it wait.
    static func seatLock(_ turn: TurnContext, _ id: UUID, _ index: Int, cancellation: DebateCancellation, host: any AnswerHost) throws -> (locks: [String], waited: Bool)? {
        var waited = false
        var workspace = turn.workspace
        let copy = SeatRuns.shared.run(seat: id)?.copy == true
        if copy, let project = workspace?.project {
            workspace?.roots = project.linkedRoots   // main is linked read-only
        }
        while !cancellation.isCancelled {
            do { return (try ProjectWork.acquire(workspace, shared: true), waited) }
            catch where ProjectWork.isBusy(error.localizedDescription) {
                if !waited {
                    waited = true
                    host.changeTurn(id, index) {
                        $0.status = copy ? L("사본 검토가 끝날 때까지 기다려요.", "Waiting for the copy review to finish.")
                            : L("다른 작업(TODO·채팅)이 메인 폴더를 쓰는 중이라 기다리는 중이에요. 끝나면 자동으로 시작해요.",
                                      "Another job (a TODO or chat) is writing the main folder, so this waits. It starts by itself when that ends.")
                        $0.lastActivityAt = Date()
                    }
                }
                Thread.sleep(forTimeInterval: RunScheduler.lockWaitStep)
            }
        }
        return nil
    }

    let plan: TurnPlan
    let id: UUID
    let index: Int
    let config: ChatConfiguration
    let forced: RouteChoice?
    let appWork: Bool     // RunPolicy.appWork: a busy project fails the turn (its scheduler tries again)
    let waitBusy: Bool
    let holder: String
    let meetingID: UUID
    let perAI: Int
    let extra: String
    var seat = false          // a blank room's agent: waits for the writable folder (seatLock)
    var coordinator = false   // the project's coordinator chat: its read-only turn gets its brief (extra) instead of the opinion note

    func run(_ context: TurnContext, question: String, history: [ChatTurn], rules: String,
             cancellation: DebateCancellation, worker: any AnswerHost, openMeeting: () -> UUID?) {
        // Inject the reference only after slash commands, mentions and route selection.
        let input = context.replyTo?.prompt(question) ?? question
        let team = plan.team, project = plan.project
        let debateLeader = !team.isEmpty && !team.contains(where: { $0.provider == config.leader }) ? team[0].provider : config.leader
        // Only work that may write takes the repository lock, once its route is known: meetings, opinions and
        // one-member answers read the project, so other chats can talk while a TODO or chat is changing it.
        var projectLocks: [String] = []
        defer { ProjectWork.release(projectLocks) }
        func lock() -> Bool {
            do { projectLocks = try ProjectWork.acquire(context.workspace); return true }
            catch { worker.finish(context, id, index, error: error.localizedDescription); return false }
        }
        // One AI's answer (SoloRun) opens ask_ai and its reviewers beside it (`peer`, Peer.swift); the turn's finish closes them.
        let choice = plan.choice
        // The team modes take the lock before they start; one AI's answer takes it once its route is known (RunScheduler.acquireWaiting).
        if [.vote, .collaboration, .debate].contains(choice) && !lock() { return }
        switch choice {
        case .meeting:
            MeetingRun(team: plan.meetingTeam, room: meetingID, id: id, index: index)
                .run(context, question: input, history: history, rules: rules, host: worker)
        case .opinion:
            // Two or more picked with @ in a project chat: each gives an opinion, read only. "Run as work" sends it again without the @.
            let name = { (accountID: String) in worker.model.accounts.first { $0.id == accountID }.map(worker.label) ?? accountID }
            let note = Discussion.routeNote(.all, by: nil, names: plan.sorting.opinionMembers.map(name), forced: true)
            worker.changeTurn(id, index, save: true) { $0.route = RouteChoice.all.route; $0.routeNote = note }
            var turn = context; turn.digestViews = true
            let binding = turn.workspace ?? worker.soloBinding(id)
            turn.workspace = Route.opinionView(binding, chatFolder: ChatFolders.folder(id).path)
            SoloRun(config: config, mentions: plan.sorting.opinionMembers, id: id, index: index,
                    extra: coordinator ? extra : Route.opinionNote(project: binding.project?.root ?? "", alone: false), peer: ([], turn.workspace ?? binding))
                .run(turn, question: input, history: history, rules: rules, solo: worker)
        case .sorted:
            let options = plan.sorting
            var judged = forced ?? (options.autoViews ? .all : .one), by: String? = options.autoViews ? L("규칙", "rule") : nil, waited = false
            var judgedBy: String?
            if options.judging {
                worker.changeTurn(id, index) { $0.status = L("어떻게 답할지 판정하는 중…", "Deciding how to answer…") }
                (judged, by) = worker.decideRoute(question: question, history: history, offered: options.offered,
                                                 pick: { worker.routeJudgeFor(room: id, answerer: options.answerer) }, room: id, picked: { judge in
                    guard let judge else { return }
                    worker.changeTurn(id, index) { $0.status = L("\(worker.judgeName(judge))가 어떻게 답할지 판정하는 중…", "\(worker.judgeName(judge)) is deciding how to answer…") }
                }, cancellation: cancellation)
                if cancellation.isCancelled { return SoloRun.end(context, id, index, stopped: true, host: worker) }
                if by != nil && by != L("규칙", "rule") { judgedBy = by }
            }
            let name = { (accountID: String) in worker.model.accounts.first { $0.id == accountID }.map(worker.label) ?? accountID }
            // Judged a meeting: the AIs found for it meet in a hidden chat of its own, as when asked for one.
            guard case .route(let sorted) = Discussion.meetingOrRoute(judged, forced: forced, canMeet: !plan.meetingTeam.isEmpty) else {
                guard let room = openMeeting() else { return worker.finish(context, id, index) }
                return MeetingRun(team: plan.meetingTeam, room: room, id: id, index: index, by: by)
                    .run(context, question: input, history: history, rules: rules, host: worker)
            }
            if sorted == .work && seat {
                do {
                    guard let got = try Self.seatLock(context, id, index, cancellation: cancellation, host: worker) else { return SoloRun.end(context, id, index, stopped: true, host: worker) }
                    projectLocks = got.locks; waited = got.waited
                } catch { return worker.finish(context, id, index, error: error.localizedDescription) }
            // Work while another writer holds the project: no waiting (only a goal waits), the plan and the card instead.
            } else if sorted == .work {
                do {
                    guard let got = try RunScheduler.acquireWaiting(context, id, index, wait: waitBusy, holder: holder, cancellation: cancellation, host: worker) else { return SoloRun.end(context, id, index, stopped: true, host: worker) }
                    projectLocks = got.locks; waited = got.waited
                } catch where ProjectWork.isBusy(error.localizedDescription) && !appWork {
                    let lead = plan.busyLead
                    return BusyPlanRun(config: config, holder: holder, note: Discussion.routeNote(.work, by: by, names: lead.map(name), forced: forced != nil),
                                       planned: by == L("규칙", "rule") || (forced == .work && history.last?.question == question),
                                       answering: lead, id: id, index: index)
                        .run(context, question: input, history: history, rules: rules, host: worker)
                } catch { return worker.finish(context, id, index, error: error.localizedDescription) }
            }
            // Who answers (sortedPlan); after members dropped out (none of them standing), whoever answers this chat now.
            let route: RouteChoice, answering: [String], mentions: [String]
            switch plan.participants(for: sorted) {
            case .noViewers:
                worker.changeTurn(id, index, save: true) {
                    $0.error = L("의견을 줄 AI가 없어요. 설정 → 채팅 → AI별 설정의 \"자동으로 부르기\"에서 로그인된 AI를 켜 주세요.",
                                 "No AI can give a view. Turn on a signed-in AI under \"Picked automatically\" in Settings → Chat → Settings by AI.")
                }
                return SoloRun.end(context, id, index, stopped: false, host: worker)
            case .noAnswerer:
                worker.changeTurn(id, index, save: true) { $0.error = L("답할 수 있는 AI가 없어요.", "No AI is available.") }
                return SoloRun.end(context, id, index, stopped: false, host: worker)
            case .answer(let r, let a, let m): (route, answering, mentions) = (r, a, m)
            }
            let note = route == .work
                ? plan.localNote ?? Discussion.routeNote(.work, by: by, names: options.doers.isEmpty ? team.map(worker.label) : options.doers.map(name),
                                              reviewers: options.autoReview && !options.checkers.isEmpty ? [L("자동으로 고른 AI가", "an AI the app picks")] : options.checkers.map(name), forced: forced != nil)
                : coordinator ? Discussion.coordinatorNote(names: answering.map(name))
                : Discussion.routeNote(route, by: by, names: answering.map(name), forced: forced != nil)
            worker.changeTurn(id, index, save: true) { $0.route = route.route; $0.routeOne = route == .one ? true : nil; $0.routeNote = note; $0.routeJudged = judgedBy != nil ? true : nil }
            let binding = context.workspace ?? worker.soloBinding(id)
            if route != .work && !(coordinator && CoordinatorCenter.openRooms) {
                var turn = context; turn.digestViews = route == .all; turn.workspace = Route.opinionView(binding, chatFolder: ChatFolders.folder(id).path)
                // Whoever answers this chat now (Auto, or the one checked): no name, so Solo picks it as for any message (AccountRule, kept, noted).
                SoloRun(config: config, mentions: mentions,
                        id: id, index: index, extra: coordinator ? extra : Route.opinionNote(project: binding.project?.root ?? "", alone: answering.count == 1),
                        peer: ([], turn.workspace ?? binding))
                    .run(turn, question: input, history: history, rules: rules, solo: worker)
            } else if coordinator && CoordinatorCenter.openRooms {
                // Full project tools and safety (folder scope, approvals, Undo backup) like blank-room agents,
                // without acquiring the repository lock so room orders and auto-merge stay unblocked.
                SoloRun(config: config, mentions: mentions,
                        id: id, index: index, extra: extra,
                        peer: ([], binding))
                    .run(context, question: input, history: history, rules: rules, solo: worker)
            } else {
                SoloRun(config: config, mentions: options.doers, pickedBy: plan.pickedBy, reviewers: options.checkers,
                        id: id, index: index, extra: (waited ? Route.waitedNote : "") + (forced == nil ? Route.workNote() : "") + extra,
                        peer: (options.checkers, binding))
                    .run(context, question: input, history: history, rules: rules, solo: worker)
            }
        case .solo:
            var waited = false
            do {
                guard let got = try RunScheduler.acquireWaiting(context, id, index, wait: waitBusy, holder: holder, cancellation: cancellation, host: worker) else { return SoloRun.end(context, id, index, stopped: true, host: worker) }
                projectLocks = got.locks; waited = got.waited
            } catch where project && !appWork && ProjectWork.isBusy(error.localizedDescription) {
                // Work picked with @ while another job writes the project: the plan and the card, as above.
                let name = { (accountID: String) in worker.model.accounts.first { $0.id == accountID }.map(worker.label) ?? accountID }
                return BusyPlanRun(config: config, holder: holder, note: plan.localNote ?? Discussion.routeNote(.work, by: nil, names: plan.called.prefix(1).map(name), forced: true),
                                   planned: false, answering: Array(plan.called.prefix(1)), id: id, index: index)
                    .run(context, question: input, history: history, rules: rules, host: worker)
            } catch { return worker.finish(context, id, index, error: error.localizedDescription) }
            // ask_ai during the answer (Peer.swift); with reviewers (a project chat with two or more members, or none checked) also
            // a review of what changed, and the lead fixes what is right.
            let binding = context.workspace ?? worker.soloBinding(id)
            if let localNote = plan.localNote { worker.changeTurn(id, index, save: true) { $0.route = RouteChoice.work.route; $0.routeNote = localNote } }
            SoloRun(config: config, mentions: plan.called, pickedBy: plan.pickedBy, reviewers: plan.reviewers,
                    id: id, index: index, extra: (waited ? Route.waitedNote : "") + extra, peer: (plan.reviewers, binding))
                .run(context, question: input, history: history, rules: rules, solo: worker)
        case .vote:
            VoteRun(team: team, leader: team.first { $0.id == config.leaderAccountID } ?? team.first { $0.provider == config.leader } ?? team[0],
                    id: id, index: index).run(context, question: input, history: history, rules: rules, host: worker)
        case .collaboration:
            CollaborationRun(team: team, leader: config.leaderAccountID, fallbackLeader: config.leader, id: id, index: index)
                .run(context, question: input, history: history, rules: rules, host: worker)
        case .debate:
            DebateRun(team: team, leader: debateLeader, perAI: perAI, id: id, index: index)
                .run(context, question: input, history: history, rules: rules, host: worker)
        }
    }
}
