import Foundation
import AIAccounts
import AIChatRecords
import AILocalization
import AISpaces
import AIRuntime
import AIWorkspace
import AIProjects

// A chat's record and where it is kept: chats/<id>.json (Conversation), its turns (ChatTurn) and settings
// (ChatConfiguration). The fields are the saved format, so they are public and keep their names; older keys stay
// (they are read, some only once). What else keeps a chat's data is told through ChatStore.links (set by the app).

// One question and how the AIs worked it out.
// The card under an answer to work that could not start because another job was writing the project: nothing waits,
// and the app does nothing until the user picks (BusyPlanRun, ChatWindow's BusyChoiceCard).
public struct BusyChoice: Codable, Equatable {
    public enum State: String, Codable { case pending, todo, later, started }
    public var state: State = .pending
    public var holder: String          // who held the project then, as the card names it ("TODO \"…\"", "채팅 '…'")
    public var title: String           // the TODO it would become: the asked work in one line
    public var detail: String          // and its detail: the message, the plan answered, the chat it came from
    public var todo: UUID?             // with state todo: the TODO made
    public init(holder: String, title: String, detail: String) { self.holder = holder; self.title = title; self.detail = detail }
}

public struct ChatTurn: Identifiable, Codable, Equatable {
    public struct Entry: Identifiable, Codable, Equatable {
        public var id = UUID()
        public var round: Int        // 1 = own answer, 2 = after reading the others
        public var speaker: String
        public var text: String
        public var failed: Bool
        public var focus: String?
        public var headline: String?  // one short line the chat shows; `text` opens on click
        public var images: [ChatImage]?  // pictures this AI made in this reply (Pictures.swift)
        public var accountID: String?    // mode 0, several AIs at once: whose reply this is (labels can repeat)
        public var meeting: UUID?        // a meeting an AI convened (convene_meeting): its hidden chat, shown as "Show the meeting"
        public var model: String?        // the model this reply ran on, when the CLI's output named it (never in `speaker`: colors and matching use it)
        public var stats: AnswerStats?    // a model on this Mac: how fast this reply came (shown under it)
        public init(id: UUID = UUID(), round: Int, speaker: String, text: String, failed: Bool, focus: String? = nil, headline: String? = nil, images: [ChatImage]? = nil, accountID: String? = nil, meeting: UUID? = nil, model: String? = nil) {
            self.id = id
            self.round = round
            self.speaker = speaker
            self.text = text
            self.failed = failed
            self.focus = focus
            self.headline = headline
            self.images = images
            self.accountID = accountID
            self.meeting = meeting
            self.model = model
        }
    }
    public var id = UUID()
    var replyTo: AnswerReply?
    var wake: Bool?
    var results: [OrderResult]?
    var answerReplyTo: [UUID]?
    public var question: String
    public var images: [ChatImage]?
    public var status = ""
    public var entries: [Entry] = []
    public var final: String?
    var inputRequest: String?  // an explicit request in the latest reply, shown in Inbox until the user replies
    public var finalImages: [ChatImage]?
    public var finalBy: String?
    public var finalModel: String?   // the model `final` ran on, when the CLI's output named it (beside finalBy, not in it)
    public var finalStats: AnswerStats?  // `final` from a model on this Mac: how fast it came (shown under it)
    public var error: String?
    public var mode: Int?  // missing in older chats means mode 1
    public var orderNote: String?
    public var jobNotes: [String]?     // a job (job_start) this answer started ended: one line each, added by the app later
    var jobFailures: [String]?         // a job of this chat failed since this answer: in Inbox until the user replies or takes it out
    var noteWrites: [NoteWrite]?       // the chat's notes this answer wrote (ChatNoteTools): one card each, added by the app
    public var endReason: String?
    public var modeVersion: Int?
    public var tasks: [CollaborationTask]?
    public var artifact: String?
    public var projectCommitted: Bool?
    public var projectPushed: Bool?
    public var backupPath: String?
    public var workspaceChanges: [WorkspaceChange]?
    public var projectLog: [String]?   // project tools this turn used, e.g. "git_push → …", newest last
    public var macLog: [String]?       // Mac control this turn did or was refused, e.g. "Click (412, 300) · Finder", newest last
    public var undone: Bool?
    public var sessionTranscript: String?
    public var debateFocus: String?
    public var maxTurns: Int?    // mode 3: total AI turns (turnsPerAI × participants)
    public var turnsPerAI: Int?  // missing in older chats, whose limit was a single total
    public var mentions: [String]?     // mode 0: accounts called with @ for this message, in order (nil = automatic)
    public var moreAnswers: [Entry]?   // mode 0: replies after the first when several AIs were called with @
    public var partial: String?        // mode 0: the reply so far while it is being written (cleared when done)
    public var partialBy: String?      // mode 0: who is writing it
    // Mode 0, several AIs answering at once (shown side by side, ChatWindow.swift): the accounts called, in order,
    // their names then, each one's reply so far while it is written, and the account of `final`.
    public var answerOrder: [String]?
    public var answerNames: [String]?
    public var partials: [String: String]?
    public var finalAccountID: String?
    public var activity: String?       // mode 0: what that AI is doing now (reading files, searching…)
    public var voteOptions: [String]?  // mode 4: the choices voted on
    public var votes: [VoteBallot]?    // mode 4: one ballot per AI, in the team's order
    var coordinatorRunID: UUID?   // local recovery only, never used to resume a portable copy
    public var askedAt: Date?          // when the message was sent (missing in older chats)
    public var answeredAt: Date?       // when the answer finished
    public var peerNotes: [Entry]?     // mode 0: opinions the AI asked for and reviews of the work (Peer.swift)
    public var peerFolded: Bool?       // collaboration "on its own" (CollabLog.swift): those cards folded into one line
    var unreviewed: Bool?              // project work went on without its review (the reviewer failed or was too slow)
    var paperCheck: PaperProject.Check?               // a paper project: the app's paper_check after this answer (PaperProject)
    public var route: ChatRoute?       // project chat with members: how this message was answered (Route.swift)
    public var routeNote: String?      // "Opinion · 3 AIs · judged by Gemma 4 E4B", shown above the answer
    public var routeOne: Bool?         // with route opinion: only the lead answered (nil: everyone did)
    public var meetingRoom: UUID?      // with route opinion: the members met in this hidden chat and `final` is their result (Meeting.swift)
    public var busyChoice: BusyChoice? // work asked while another job held the project: the plan was answered and the card asks the user (BusyPlanRun)
    var routeJudged: Bool?             // the route above is a model's verdict (Route.swift), so sending it again another way is a correction
    // With route opinion and several answers: one AI's summary of all of them, shown first with the answers folded under it
    // (OpinionDigest.run). `final`/`moreAnswers` keep the answers themselves, as before.
    public var digest: String?
    public var digestStances: [String: String]?  // speaker name → 1~3단어 입장 (nil: 없음); the names are answerNames (Column.name)
    public var digestBy: String?
    public var digestAccountID: String?
    public var digestModel: String?
    public var answersOpen: Bool?      // with a digest: the answers unfolded (nil: folded)
    // Project work: the step list (the AI's, then the app's review steps), why it last changed, when the AI last
    // did something (the chat says "last activity 4 min ago", never "stuck") and whether an approval card waits.
    public var plan: [WorkStep]?
    public var planNote: String?
    public var goalNote: String?             // Goal 턴: 이 턴에서 Goal 항목이 어떻게 바뀌었는지 한 줄 (nil: Goal 없는 턴)
    public var lastActivityAt: Date?
    public var waitingApproval: Bool?
    public var spaceDraft: SpaceDraftNote?   // the Space this answer made: a preview card under it (SpaceView.swift)
    public var spaceEdits: [SpaceSyncNote]?  // Spaces this answer changed in the Spaces folder, as checked after it (SpaceLibrary.sync)
    public var followUps: [String]?          // messages sent while it answered that the AI read in this answer (steering)
    public var cutOff: Bool?                 // `final` is a reply cut off before its end (the CLI failed, the app quit): Try again continues it
    public var stoppedBy: String?            // why a run that did not finish stopped: "user" (Stop), "app" (a TODO's stop, an app cancel), "quit"
    public init(id: UUID = UUID(), question: String, images: [ChatImage]? = nil, status: String = "", entries: [Entry] = [], final: String? = nil, finalImages: [ChatImage]? = nil, finalBy: String? = nil, error: String? = nil, mode: Int? = nil, orderNote: String? = nil, endReason: String? = nil, modeVersion: Int? = nil, tasks: [CollaborationTask]? = nil, artifact: String? = nil, projectCommitted: Bool? = nil, projectPushed: Bool? = nil, backupPath: String? = nil, workspaceChanges: [WorkspaceChange]? = nil, projectLog: [String]? = nil, undone: Bool? = nil, sessionTranscript: String? = nil, debateFocus: String? = nil, maxTurns: Int? = nil, turnsPerAI: Int? = nil, mentions: [String]? = nil, moreAnswers: [Entry]? = nil, partial: String? = nil, partialBy: String? = nil, answerOrder: [String]? = nil, answerNames: [String]? = nil, partials: [String: String]? = nil, finalAccountID: String? = nil, activity: String? = nil, voteOptions: [String]? = nil, votes: [VoteBallot]? = nil, askedAt: Date? = nil, answeredAt: Date? = nil, peerNotes: [Entry]? = nil, peerFolded: Bool? = nil, route: ChatRoute? = nil, routeNote: String? = nil, routeOne: Bool? = nil, meetingRoom: UUID? = nil, plan: [WorkStep]? = nil, planNote: String? = nil, lastActivityAt: Date? = nil, waitingApproval: Bool? = nil, spaceDraft: SpaceDraftNote? = nil, spaceEdits: [SpaceSyncNote]? = nil) {
        self.id = id
        self.question = question
        self.images = images
        self.status = status
        self.entries = entries
        self.final = final
        self.finalImages = finalImages
        self.finalBy = finalBy
        self.error = error
        self.mode = mode
        self.orderNote = orderNote
        self.endReason = endReason
        self.modeVersion = modeVersion
        self.tasks = tasks
        self.artifact = artifact
        self.projectCommitted = projectCommitted
        self.projectPushed = projectPushed
        self.backupPath = backupPath
        self.workspaceChanges = workspaceChanges
        self.projectLog = projectLog
        self.undone = undone
        self.sessionTranscript = sessionTranscript
        self.debateFocus = debateFocus
        self.maxTurns = maxTurns
        self.turnsPerAI = turnsPerAI
        self.mentions = mentions
        self.moreAnswers = moreAnswers
        self.partial = partial
        self.partialBy = partialBy
        self.answerOrder = answerOrder
        self.answerNames = answerNames
        self.partials = partials
        self.finalAccountID = finalAccountID
        self.activity = activity
        self.voteOptions = voteOptions
        self.votes = votes
        self.askedAt = askedAt
        self.answeredAt = answeredAt
        self.peerNotes = peerNotes
        self.peerFolded = peerFolded
        self.route = route
        self.routeNote = routeNote
        self.routeOne = routeOne
        self.meetingRoom = meetingRoom
        self.plan = plan
        self.planNote = planNote
        self.lastActivityAt = lastActivityAt
        self.waitingApproval = waitingApproval
        self.spaceDraft = spaceDraft
        self.spaceEdits = spaceEdits
    }
}

// Times under the messages and the day lines between them, like the desktop apps.
public enum ChatTime {
    static func calendar(_ language: AppLanguage) -> Calendar {
        var calendar = Calendar.current
        calendar.locale = language.locale
        return calendar
    }

    private static func format(_ template: String, _ date: Date, _ language: AppLanguage) -> String {
        let formatter = DateFormatter()
        formatter.locale = language.locale
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }

    // "오후 3:12" today, "어제 오후 3:12", then "10월 24일 오후 3:12" (with the year when not this year).
    public static func stamp(_ date: Date, now: Date = Date(), language: AppLanguage = .current) -> String {
        let calendar = calendar(language)
        let time = format("jmm", date, language)
        if calendar.isDate(date, inSameDayAs: now) { return time }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return (language == .korean ? "어제 " : "Yesterday ") + time
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return format(sameYear ? "MMMdjmm" : "yMMMdjmm", date, language)
    }

    // The line above the first message of each day: "10월 24일 (토)" / "Sat, Oct 24".
    public static func day(_ date: Date, now: Date = Date(), language: AppLanguage = .current) -> String {
        let calendar = calendar(language)
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        if language == .korean {
            return format(sameYear ? "MMMd" : "yMMMd", date, language) + " (" + format("EEE", date, language) + ")"
        }
        return format(sameYear ? "EEEMMMd" : "EEEyMMMd", date, language)
    }

    // When the turn happened, for the day lines: older turns have no time of their own,
    // except the chat's last turn, which ended about when the chat was last changed.
    public static func when(_ turn: ChatTurn, last: Bool, updatedAt: Date) -> Date? {
        turn.askedAt ?? (last ? updatedAt : nil)
    }
}

// How much each AI may say per turn in the discussion modes. The user mostly reads the one-line
// headlines and the final answer, so turns can be longer; longer turns cost more usage because every
// later turn re-reads the whole transcript.
public enum SpeechLength {
    // 0 = no limit (the default): the AI says what its point needs. The user mostly reads the one-line
    // headlines and the final answer, and sessions send each AI only what is new, so longer turns cost less
    // than they seem.
    public static let unlimited = 0, short = 400, standard = 800, long = 1500
    public static let all = [unlimited, short, standard, long]

    public static func clamp(_ value: Int?) -> Int { all.contains(value ?? -1) ? value! : unlimited }

    public static func name(_ value: Int) -> String {
        switch value {
        case short: return L("짧게 · 400자", "Short · 400 chars")
        case standard: return L("보통 · 800자", "Medium · 800 chars")
        case long: return L("길게 · 1500자", "Long · 1500 chars")
        default: return L("제한 없음", "No limit")
        }
    }

    public static func rule(_ value: Int) -> String {
        switch value {
        case short: return "Use 2–4 sentences, at most 400 characters"
        case standard: return "Use up to about 8 sentences or a short list with your evidence, at most 800 characters"
        case long: return "Be thorough: up to about 15 sentences or a structured list with evidence, examples and sources, at most 1500 characters"
        default: return "Take the length your point needs: full reasoning, evidence, numbers and examples, with no padding, repetition or restating of others"
        }
    }
}

// One group chat, saved as ~/Library/Application Support/AI Illuminati/chats/<id>.json.
// `summary` is a few lines about everything so far; it is what the AIs get as context.
public struct ChatConfiguration: Codable {
    public var mode = 1
    public var order: [Account.Provider]
    // Every cloud AI takes part by default (Gemini too since it got the app's tools); chats that saved a list keep it.
    public var participants: [Account.Provider]
    public var leader: Account.Provider
    public var maxTurns: Int?    // old total limit, no longer used
    public var turnsPerAI: Int?  // mode 3: turns each AI may speak (default 4)
    public var speechLength: Int? // discussion modes: characters per AI turn (no limit by default, or 400 / 800 / 1500)
    public var keepSessions: Bool?   // no longer used: sessions are always kept (older chats may have saved false)
    public var sessionsOn: Bool { true }
    public var modeVersion: Int?
    public var accountIDs: [String]?
    public var leaderAccountID: String?
    public var voteSkippedIDs: [String]?  // mode 4: accounts turned off; every other account votes
    public var soloAccountID: String?      // mode 0: the account picked by hand (nil = automatic)
    public var lastSoloAccountID: String?  // mode 0: who answered last; it keeps going while it has usage left
    // mode 0: the chat's members (ChatPicks.memberIDs, ChatMembers). Two or more: in a plain chat they all answer every message at the
    // same time; in a project chat the lead works and the others review (Peer.swift). One member is the same as
    // soloAccountID; nil or empty = automatic. Not synced: account IDs differ per Mac.
    public var memberIDs: [String]?
    public var leadID: String?             // the member picked by hand to do the work (nil = the app picks and keeps one)
    // mode 0: the message box's model, for the one account picked by hand (soloAccountID) only, and its thinking level
    // for this chat's answers; nil = Auto (the account's setting in Settings by AI). Kept until changed; picking another
    // account or Auto sets the model back to Auto (Discussion.pickAccountAuto, toggleMember).
    public var model: String?
    public var effort: String?
    public var school: Bool?               // older: the side the first answer picked (no longer used; Enterprise.swift)
    // Older review settings, read once to make the reviewer a member (ChatMembers.migrated).
    public var peerReview: Bool?
    public var peerAccountID: String?
    public var lastReviewSHA: String?
    public var lastReviewAt: Date?
    public var nextReviewAt: Date?
    public var pendingReview: String?
    public init(mode: Int = 1, order: [Account.Provider] = Account.Provider.allCases.filter { $0.traits.kind == .cloud }, participants: [Account.Provider] = Account.Provider.allCases.filter { $0.traits.kind == .cloud }, leader: Account.Provider = Account.Provider.allCases.first { $0.traits.kind == .cloud }!, maxTurns: Int? = nil, turnsPerAI: Int? = nil, speechLength: Int? = nil, keepSessions: Bool? = nil, modeVersion: Int? = nil, accountIDs: [String]? = nil, leaderAccountID: String? = nil, voteSkippedIDs: [String]? = nil, soloAccountID: String? = nil, lastSoloAccountID: String? = nil, memberIDs: [String]? = nil, leadID: String? = nil, school: Bool? = nil, peerReview: Bool? = nil, peerAccountID: String? = nil, lastReviewSHA: String? = nil, lastReviewAt: Date? = nil, nextReviewAt: Date? = nil, pendingReview: String? = nil) {
        self.mode = mode
        self.order = order
        self.participants = participants
        self.leader = leader
        self.maxTurns = maxTurns
        self.turnsPerAI = turnsPerAI
        self.speechLength = speechLength
        self.keepSessions = keepSessions
        self.modeVersion = modeVersion
        self.accountIDs = accountIDs
        self.leaderAccountID = leaderAccountID
        self.voteSkippedIDs = voteSkippedIDs
        self.soloAccountID = soloAccountID
        self.lastSoloAccountID = lastSoloAccountID
        self.memberIDs = memberIDs
        self.leadID = leadID
        self.school = school
        self.peerReview = peerReview
        self.peerAccountID = peerAccountID
        self.lastReviewSHA = lastReviewSHA
        self.lastReviewAt = lastReviewAt
        self.nextReviewAt = nextReviewAt
        self.pendingReview = pendingReview
    }
}

public struct Conversation: Identifiable, Codable {
    public var id = UUID()
    public var title = L("새 대화", "New chat")
    public var createdAt = Date()
    public var updatedAt = Date()
    public var turns: [ChatTurn] = []
    public var summary = ""
    public var configuration: ChatConfiguration?
    public var documents: [RoomDocument]?
    public var workspace: WorkspaceBinding?
    public var pinned: Bool?   // kept at the top of the list
    public var origin: SyncOrigin?       // continued on this Mac from another Mac's copy (DeviceSync.swift)
    public var shareToDevices: Bool?     // shown on your other Macs (when only chosen chats are shared)
    // Locked by the user as an Enterprise chat (Enterprise.swift); never removed. nil = an open chat.
    public var enterpriseLock: EnterpriseLock?
    // A meeting's own chat (Meeting.swift): the message it was held for. Not listed, searched or synced; deleted with that chat.
    public var meetingOf: MeetingLink?
    // A sub-room (Delegate.swift): the main room's split it works for. It is attached like a meeting (meetingOf) too.
    public var subOf: SubRoomLink?
    // A Claude subagent's record (AgentRooms.swift): attached like a meeting (meetingOf) too, read only.
    public var agentOf: AgentRoomLink?
    // A project coordinator's agent chat (CoordinatorChatsApp): the coordinator chat and the step it works on; folded under it.
    var coordinatorAgent: CoordinatorAgentLink?
    // A project's coordinator chat (CoordinatorChats): the project's groupKey. One per project; its plan is the ledger.
    var coordinatorOf: String?
    // A blank room (OpenRooms): the coordinator chat it belongs to. Its posts are in its RoomLog; it has no turns.
    var openRoom: OpenRoomLink?
    // An agent's hidden chat in a blank room (OpenRooms): it runs there and its answers are posted in the room.
    var seatOf: SeatLink?
    // Messages sent while it answered, waiting for the answer to end (Discussion.flushQueue sends them together).
    public var queued: [QueuedMessage]?
    // What the user asked this project chat to finish (ChatGoal.swift): the work goes on until every item is done or blocked.
    public var goal: ChatGoal?
    var reviewNotes: [ReviewNote]?

    static var coordinatorTitle: String { L("코디네이터", "Coordinator") }

    // Older coordinators may have the first question saved as their title.
    func displayTitle(projectName: String? = nil) -> String {
        guard coordinatorOf != nil else { return title }
        guard let projectName, !projectName.isEmpty else { return Self.coordinatorTitle }
        return Self.coordinatorTitle + " · " + projectName
    }

    // Something worth keeping: messages, materials or a linked folder. A chat with only settings is
    // "blank": it is not kept in the list once you leave it.
    public var hasContent: Bool { !turns.isEmpty || !(documents ?? []).isEmpty || workspace != nil }
    var sidebarParent: UUID? { meetingOf?.room ?? subOf?.room ?? agentOf?.room ?? coordinatorAgent?.room }
    public init(id: UUID = UUID(), title: String = L("새 대화", "New chat"), createdAt: Date = Date(), updatedAt: Date = Date(), turns: [ChatTurn] = [], summary: String = "", configuration: ChatConfiguration? = nil, documents: [RoomDocument]? = nil, workspace: WorkspaceBinding? = nil, pinned: Bool? = nil, origin: SyncOrigin? = nil, shareToDevices: Bool? = nil, enterpriseLock: EnterpriseLock? = nil, meetingOf: MeetingLink? = nil) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.turns = turns
        self.summary = summary
        self.configuration = configuration
        self.documents = documents
        self.workspace = workspace
        self.pinned = pinned
        self.origin = origin
        self.shareToDevices = shareToDevices
        self.enterpriseLock = enterpriseLock
        self.meetingOf = meetingOf
    }
}

// A sub-room's place (Delegate.swift): sub-room `n` of split `split` of main room `room`.
public struct SubRoomLink: Codable, Equatable {
    public var room: UUID
    public var split: String
    public var n: Int
    public init(room: UUID, split: String, n: Int) { self.room = room; self.split = split; self.n = n }
}

// A coordinator's agent chat: the coordinator chat `room` and the ledger step it was made for.
struct CoordinatorAgentLink: Codable, Equatable {
    var room: UUID
    var step: String
}

struct OpenRoomLink: Codable, Equatable {
    var coordinator: UUID
    var number: Int         // "R1" for the coordinator and the user: the count of its day
    var dayKey: String?     // "20270102", the day it was made; nil: from before daily numbers
    var key: String { dayKey.map { "\($0)-R\(number)" } ?? "R\(number)" }
    // Agents and the coordinator name another day's room by its key (OpenRooms.room finds it).
    func name(today: String = RoomOrder.today()) -> String { dayKey == nil || dayKey == today ? "R\(number)" : key }
    // The screens: "R1", another day's room with a quiet "R1 · 01/01".
    func tag(today: String = RoomOrder.today()) -> String {
        guard let dayKey, dayKey != today else { return "R\(number)" }
        return "R\(number) · " + RoomOrder.shortDay(dayKey, today: today)
    }
}
struct SeatLink: Codable, Equatable {
    var room: UUID
    var tree: SubWork.Tree? // its own copy (work tree); nil: the project's main folder
    var discarded: Bool?
    var seen = 0            // the newest post it was given
}

// A subagent's record (AgentRooms.swift): the Agent call `toolUseID` made in the answer to turn `turn` of chat `room`.
public struct AgentRoomLink: Codable, Equatable {
    public var room: UUID
    public var turn: UUID
    public var toolUseID: String
    public var description: String?
    public var type: String?
    public var running: Bool
    public var failed: Bool?
    public var lastTool: String?   // what it does now, for the sidebar row
    public var endedAt: Date?
    public init(room: UUID, turn: UUID, toolUseID: String, description: String? = nil, type: String? = nil, running: Bool = true) {
        self.room = room; self.turn = turn; self.toolUseID = toolUseID; self.description = description; self.type = type; self.running = running
    }
}

// A message sent while its chat was answering, as it was typed: read again (its @ and /way) when it is sent.
public struct QueuedMessage: Identifiable, Codable, Equatable {
    public var id = UUID()
    public var text: String
    public var images: [ChatImage]?
    public var mentions: [String]?   // accounts picked from the @ list
    public var route: String?        // the way picked with the chip (RouteChoice raw value)
    public var sentAt = Date()
    // Kept apart from typed text so slash commands, @ names and whitespace cleanup skip code.
    var replyTo: AnswerReply?
    var reviewText: String?
    var reviewIDs: [UUID]?
    static func review(_ text: String) -> Self {
        var message = Self(text: "")
        message.reviewText = text
        return message
    }
    func includingReview(_ typed: String) -> String {
        guard let reviewText else { return typed }
        return typed.isEmpty ? reviewText : typed + "\n\n" + reviewText
    }
    public init(id: UUID = UUID(), text: String, images: [ChatImage]? = nil, mentions: [String]? = nil, route: String? = nil, sentAt: Date = Date()) {
        self.id = id; self.text = text; self.images = images; self.mentions = mentions; self.route = route; self.sentAt = sentAt
    }
}

// Chats saved before Illuminati name the old local models' accounts: read as Illuminati (ModelHub.localID(oldID:)), each list
// without repeats, and an answer without its model name gets the old model's (so it still says which model answered).
// Saved with the new ids the next time the chat changes. A vote skipped Illuminati only when it skipped every old model.
extension Conversation {
    func illuminatiAliased() -> Conversation {
        func old(_ id: String?) -> Bool { id.map(ModelHub.isOldLocalID) == true }
        func title(_ id: String?) -> String? { id.flatMap(ModelHub.displayName(oldID:)) }
        var chat = self
        if var c = chat.configuration {
            let skippedAll = c.voteSkippedIDs.map { skipped in ModelHub.localModelTitles.allSatisfy { skipped.contains($0.id) } && skipped.contains(where: ModelHub.isOldLocalID) } ?? false
            c.memberIDs = c.memberIDs.map(ModelHub.localIDs(oldIDs:)); c.accountIDs = c.accountIDs.map(ModelHub.localIDs(oldIDs:))
            c.voteSkippedIDs = c.voteSkippedIDs.map { list in ModelHub.localIDs(oldIDs: list.filter { !ModelHub.isOldLocalID($0) } + (skippedAll ? [Illuminati.id] : [])) }
            if old(c.soloAccountID) { c.model = nil }
            c.soloAccountID = c.soloAccountID.map(ModelHub.localID(oldID:)); c.leadID = c.leadID.map(ModelHub.localID(oldID:))
            c.leaderAccountID = c.leaderAccountID.map(ModelHub.localID(oldID:)); c.lastSoloAccountID = c.lastSoloAccountID.map(ModelHub.localID(oldID:))
            c.peerAccountID = c.peerAccountID.map(ModelHub.localID(oldID:))
            chat.configuration = c
        }
        func entry(_ e: ChatTurn.Entry) -> ChatTurn.Entry {
            guard old(e.accountID) else { return e }
            var e = e
            e.model = e.model ?? title(e.accountID); e.accountID = Illuminati.id
            return e
        }
        for t in chat.turns.indices {
            var turn = chat.turns[t]
            turn.entries = turn.entries.map(entry); turn.moreAnswers = turn.moreAnswers?.map(entry); turn.peerNotes = turn.peerNotes?.map(entry)
            if old(turn.finalAccountID) { turn.finalModel = turn.finalModel ?? title(turn.finalAccountID); turn.finalAccountID = Illuminati.id }
            turn.digestAccountID = turn.digestAccountID.map(ModelHub.localID(oldID:))
            turn.answerOrder = turn.answerOrder?.map { ModelHub.localID(oldID: $0) }   // kept in step with answerNames
            turn.mentions = turn.mentions.map(ModelHub.localIDs(oldIDs:))
            if let partials = turn.partials, partials.keys.contains(where: ModelHub.isOldLocalID) {
                turn.partials = Dictionary(partials.map { (ModelHub.localID(oldID: $0.key), $0.value) }) { a, _ in a }
            }
            turn.tasks = turn.tasks?.map { task in var task = task; task.accountID = ModelHub.localID(oldID: task.accountID); return task }
            chat.turns[t] = turn
        }
        chat.queued = chat.queued?.map { message in var message = message; message.mentions = message.mentions.map(ModelHub.localIDs(oldIDs:)); return message }
        return chat
    }
}

public enum ChatStore {
    public static let dir = ChatPaths.dir

    // What else keeps a chat's data or hears of its changes, set once by the app before the first chat loads
    // (`ChatLinksApp.connect`): the chat side calls none of them by name. Unset (a program that did not connect):
    // only the chat's own files under `dir` are written and removed.
    public struct Links {
        public var purge: [(UUID) throws -> Void] = []          // in order, before the chat's own files: its AI sessions, its backups
        public var documents: (UUID) -> URL? = { _ in nil }      // its attached documents' folder, removed after `<id>.work`
        public var saved: (Conversation) -> Void = { _ in }
        public var deleted: (UUID) -> Void = { _ in }
        public var finished: (Conversation?) -> Void = { _ in }  // a chat finished answering
        public var locked: (Conversation) -> Void = { _ in }     // a chat was locked (Enterprise or personal)
        public var remote: (RemoteChat) -> SyncSnapshot? = { _ in nil }   // another Mac's copy, read to be shown
        public init(purge: [(UUID) throws -> Void] = [], documents: @escaping (UUID) -> URL? = { _ in nil },
                    saved: @escaping (Conversation) -> Void = { _ in }, deleted: @escaping (UUID) -> Void = { _ in },
                    finished: @escaping (Conversation?) -> Void = { _ in }, locked: @escaping (Conversation) -> Void = { _ in },
                    remote: @escaping (RemoteChat) -> SyncSnapshot? = { _ in nil }) {
            self.purge = purge; self.documents = documents; self.saved = saved; self.deleted = deleted
            self.finished = finished; self.locked = locked; self.remote = remote
        }
    }
    public static var links = Links()

    // Migration needs original IDs, so apply model aliases only in loadAll.
    private static func readChats<T>(_ transform: (Conversation) -> T?) -> [T] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return files.compactMap { name in
            guard name.hasSuffix(".json"),
                  let data = try? Data(contentsOf: URL(fileURLWithPath: dir + "/" + name)),
                  let chat = try? decoder.decode(Conversation.self, from: data) else { return nil }
            return transform(chat)
        }
    }

    public static func loadAll() -> [Conversation] {
        readChats { $0.illuminatiAliased() }.sorted { $0.updatedAt > $1.updatedAt }
    }

    // The old local model each chat's last local answer came from (the move to Illuminati keeps it as the chat's model).
    public static func lastLocalModels(_ ids: [String]) -> [(room: String, model: String)] {
        readChats { chat in
            let config = chat.configuration
            let picked = [config?.leadID, config?.soloAccountID].compactMap { $0 }.first { ids.contains($0) }
            let answered = chat.turns.reversed().lazy.flatMap { turn in
                ([turn.finalAccountID] + turn.entries.map(\.accountID) + (turn.moreAnswers ?? []).map(\.accountID)).compactMap { $0 }
            }.first { ids.contains($0) }
            return (picked ?? answered ?? config?.lastSoloAccountID.flatMap { ids.contains($0) ? $0 : nil }).map { (chat.id.uuidString, $0) }
        }
    }

    public static func save(_ conversation: Conversation) { _ = persist(conversation) }

    // nil means there is intentionally no file for this blank chat.
    static func persist(_ conversation: Conversation) -> Bool? {
        guard !conversation.turns.isEmpty || conversation.configuration != nil || !(conversation.documents ?? []).isEmpty || conversation.workspace != nil else { return nil }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        let file = URL(fileURLWithPath: dir + "/\(conversation.id.uuidString).json")
        // A failed write must not announce an unsaved revision to other Macs.
        do { try encoder.encode(conversation).write(to: file, options: .atomic) }
        catch { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        links.saved(conversation)
        return true
    }

    public static func delete(_ conversation: Conversation) throws {
        // First what the chat keeps elsewhere (its session transcripts, its backups); a failure keeps every file below.
        for purge in links.purge { try purge(conversation.id) }
        let work = URL(fileURLWithPath: dir).appendingPathComponent(conversation.id.uuidString + ".work")
        if FileManager.default.fileExists(atPath: work.path) { try FileManager.default.removeItem(at: work) }
        if let documents = links.documents(conversation.id), FileManager.default.fileExists(atPath: documents.path) {
            try FileManager.default.removeItem(at: documents)
        }
        let assets = dir + "/\(conversation.id.uuidString).assets"
        if FileManager.default.fileExists(atPath: assets) { try FileManager.default.removeItem(atPath: assets) }
        let path = dir + "/\(conversation.id.uuidString).json"
        if FileManager.default.fileExists(atPath: path) {
            try FileManager.default.removeItem(atPath: path)
        }
        links.deleted(conversation.id)
    }
}

extension ChatTurn.Entry {
    // AIs begin each reply with "TL;DR: …". That line becomes the headline; the rest is the full reply.
    public static func reply(round: Int, speaker: String, text: String) -> Self {
        var entry = Self(round: round, speaker: speaker, text: text, failed: false)
        (entry.headline, entry.text) = ReplyHeadline.split(text)
        return entry
    }

    // The line shown in the chat. Older replies, or an AI that skipped the TL;DR line, use the first sentence.
    public var shortLine: String {
        if let headline, !headline.isEmpty { return headline }
        let flat = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "*", with: "")
            .trimmingCharacters(in: .whitespaces)
        var sentence = flat
        for end in [". ", "? ", "! ", "。"] {
            if let range = sentence.range(of: end) { sentence = String(sentence[..<range.lowerBound]) + end.trimmingCharacters(in: .whitespaces) }
        }
        return sentence.count > 90 ? String(sentence.prefix(88)) + "…" : sentence
    }
}
