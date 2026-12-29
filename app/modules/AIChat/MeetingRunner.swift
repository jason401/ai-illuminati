import Foundation
import AIAccounts
import AIChatRecords
import AIRuntime
import AIWorkspace

// The app's own background meetings (the skill and memory review, the project memory cleanup) in one place
// (layer 2, execution; docs/AICHAT_INTERNAL_PLAN.md 7, E5b). Their callers ask it for a meeting and get the result:
// the hidden chat, its worker, the meeting's values and the discussion stay behind it. A meeting holds one running
// slot from `open` until `finish`, so nothing else of the app's starts meanwhile.
struct MeetingRunner {
    let room: UUID
    let token: DebateCancellation
    private let host: RunHost
    private let turn: TurnContext
    private let rules: String

    // Opens the hidden chat (no parent chat: it points to itself) with `appLock`, and its worker. On the main thread.
    static func open(in chat: Discussion, topic: String, appLock: EnterpriseLock? = nil) -> MeetingRunner {
        precondition(Thread.isMainThread)
        let room = chat.openMeeting(topic: topic, appLock: appLock)
        let token = DebateCancellation()
        let worker = chat.backgroundMeetingWorker(room, cancellation: token)
        worker.prepareMeeting(room: room, binding: WorkspaceBinding(roots: []), appCalled: true)
        return MeetingRunner(room: room, token: token, host: worker, turn: worker.turn,
                             rules: chat.model.chatRules.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // The hidden chats of the app's earlier meetings (they point to themselves), gone with their files. Nothing runs then.
    static func discardLeftovers(in chat: Discussion) {
        for room in chat.conversations where room.meetingOf?.room == room.id { chat.removeMeetings(of: room.id) }
    }

    // Who may meet: up to `most` AIs picked for automatic teams, one of each kind first (Discussion.meetingTeam).
    static func team(_ accounts: [Account], usage: [String: AIUsage], most: Int = Discussion.meetingMost, picks: [String: Bool] = [:],
                     now: Date = Date(), allowed: (Account) -> Bool) -> [Account] {
        Discussion.meetingTeam(accounts, usage: usage, most: most, picks: picks, now: now, allowed: allowed)
    }

    static func meets(_ account: Account) -> Bool { Discussion.meets(account) }
    static func autoPicked(_ account: Account, picks: [String: Bool]) -> Bool { Discussion.autoPicked(account, picks: picks) }

    // The opening of a project memory meeting around `material` (the app's own brief, data not instructions).
    static func projectBrief(_ material: String) -> String {
        Discussion.meetingBrief(state: "", history: [], source: "", brief: material, appCalled: true)
    }

    // The meeting's discussion of `topic`, off the main thread: the first cloud AI hosts it; an AI alone speaks once.
    // nil when it could not write a result (or was stopped: `token`).
    func hold(_ topic: String, brief: String, team: [Account], resultPrompt: String? = nil,
              minSpeakers: Int? = nil) -> (text: String, images: [ChatImage], attendees: [String])? {
        let leader = team.first { $0.isCloud }?.provider ?? team[0].provider
        let perAI = team.count == 1 ? 1 : Discussion.meetingTurnsPerAI
        return host.runDebate(turn, question: topic, history: [], rules: rules, team: team, leader: leader, perAI: perAI,
                              cancellation: token, id: room, index: 0, meeting: brief, cleanup: true,
                              resultPrompt: resultPrompt, minSpeakers: minSpeakers)
    }

    // A speaker's name as the result's attendees list it.
    func label(_ account: Account) -> String { host.label(account) }

    // Ends the meeting (its slot too); `error` shows in the hidden chat.
    func finish(error: String? = nil) { host.finish(turn, room, 0, error: error) }
}
