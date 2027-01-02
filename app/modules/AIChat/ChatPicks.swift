import Foundation
import AIAccounts
import AIChatRecords
import AIRuntime
import AIProjects
import AILocalization

// The message box's chips, the phone's lists and who answers next. Discussion supplies the current values
// at each call and saves edits through configure. Each chat carries its own Enterprise lock.
struct ChatPicks {
    let model: any ChatSettings
    let chat: (UUID) -> Conversation
    // The open chat (the short forms below) and what was typed after @ in its message box: read only when asked, so the
    // calls from a worker thread (chatPicks, soloNext(room:)) read no more of the window than they did.
    let currentID: () -> UUID
    let mentionQuery: () -> String?
    let label: (Account) -> String

    private func configuration(of room: UUID) -> ChatConfiguration { Discussion.configuration(of: chat(room)) }

    // Who answers the next message if it were sent now (shown under the message box). In an Enterprise chat
    // only accounts of its organization (Enterprise.swift).
    var soloNext: Account? { soloNext(room: currentID()) }
    func soloNext(room: UUID) -> Account? { Self.soloNext(chat(room), model: model) }
    // From the chat's values alone, so SoloRun asks it through RunHost's `conversation` and `model`.
    static func soloNext(_ chat: Conversation, model: any ChatSettings) -> Account? {
        let config = Discussion.configuration(of: chat), lock = chat.enterpriseLock, off = autoOff(model)
        if let id = config.soloAccountID, let chosen = model.accounts.first(where: { $0.id == id }), Enterprise.permits(chosen, lock: lock) { return chosen }
        // Every cloud AI switched off in Settings: Gemma on this Mac, as when they are all out of usage. A new message's pick,
        // so it is the account the answer loop takes first.
        return AutoPick.choose(model.accounts, usage: model.latestUsage, lock: lock, current: config.lastSoloAccountID, excluded: off,
                               rank: .resetPace, moment: .newMessage)
            ?? (off.isEmpty ? nil : lastResort(model, usage: model.latestUsage, excluded: []))
    }

    // The chat's members, in order: memberIDs, else what an older chat picked (see ChatMembers.migrated).
    var memberIDs: [String] { memberIDs(room: currentID()) }
    func memberIDs(room: UUID) -> [String] { memberIDs(configuration(of: room), room: room) }
    private func memberIDs(_ config: ChatConfiguration, room: UUID) -> [String] {
        ChatMembers.migrated(config, accounts: model.accounts, lock: chat(room).enterpriseLock)
    }

    // Only older review chats need a write. Even an empty configure would save the chat and move it up.
    func settleMembers(room: UUID) -> ((inout ChatConfiguration) -> Void)? {
        let config = configuration(of: room)
        guard config.memberIDs == nil, config.peerReview == true else { return nil }
        let ids = memberIDs(config, room: room)
        return { c in
            c.memberIDs = ids.isEmpty ? nil : ids; c.soloAccountID = ids.count == 1 ? ids[0] : nil
            c.peerReview = nil; c.peerAccountID = nil; c.pendingReview = nil; c.nextReviewAt = nil; c.lastReviewSHA = nil; c.lastReviewAt = nil
        }
    }

    // A model belongs to the account it was picked for. Auto clears both, leaving the thinking level alone.
    static func pickAccountAuto(_ c: inout ChatConfiguration) {
        c.soloAccountID = nil; c.memberIDs = nil; c.leadID = nil; c.model = nil
        c.peerReview = nil; c.peerAccountID = nil; c.pendingReview = nil
    }

    // One member answers alone, none is automatic. Checking a local model replaces the chat's other one.
    func toggleMember(_ config: inout ChatConfiguration, _ id: String, room: UUID) {
        config.model = nil
        var ids = memberIDs(config, room: room)
        if let at = ids.firstIndex(of: id) { ids.remove(at: at) } else {
            if model.accounts.first(where: { $0.id == id })?.isLocal == true {
                ids.removeAll { other in model.accounts.contains { $0.id == other && $0.isLocal } }
            }
            ids.append(id)
        }
        config.memberIDs = ids.isEmpty ? nil : ids
        config.soloAccountID = ids.count == 1 ? ids[0] : nil
        if let lead = config.leadID, !ids.contains(lead) { config.leadID = nil }
    }

    // The phone picks one account. Keep its model only if it already answered alone.
    func pickAccount(_ c: inout ChatConfiguration, _ id: String, room: UUID) {
        if memberIDs(c, room: room) != [id] { c.model = nil }
        c.memberIDs = [id]; c.soloAccountID = id; c.leadID = nil
        c.peerReview = nil; c.peerAccountID = nil; c.pendingReview = nil
    }

    static func pickModel(_ c: inout ChatConfiguration, _ model: String?) { c.model = model }
    static func pickEffort(_ c: inout ChatConfiguration, _ level: String?) { c.effort = level }

    // Accounts the app may not pick by itself (Settings by AI, "Picked automatically"); picking one by hand still works.
    var autoOff: Set<String> { Self.autoOff(model) }
    // Also an account out of credits for a few hours (OrderModelAccess.blocked): nothing shows it in the usage readings.
    static func autoOff(_ model: any ChatSettings) -> Set<String> {
        Set(model.accounts.filter { !Discussion.autoPicked($0, picks: model.autoTeamPicks) }.map(\.id)).union(OrderModelAccess.blocked())
    }

    // Members who take part in the next message: only when two or more are checked, skipping accounts that need
    // sign-in or have no usage left (if fewer than two remain, the usual single answer runs).
    func standingMembers() -> [String] { standingMembers(room: currentID()) }
    func standingMembers(room: UUID) -> [String] {
        let ids = memberIDs(room: room)
        guard ids.count >= 2 else { return [] }
        let ready = ids.filter { id in
            guard let account = model.accounts.first(where: { $0.id == id }) else { return false }
            let usage = model.latestUsage[id]
            return (account.isCloud || model.localEnabled) && usage?.needsLogin != true && (usage?.leftNow ?? 50) > 0
        }
        return ready.count >= 2 ? ready : []
    }

    // Who does the work among the members taking part, and who reviews. The lead is the one picked by hand, else the app
    // picks it like Auto (AccountRule: the one who worked last while it keeps 10%, else the best pace; PickSource.app).
    // nil: fewer than two members take part (or no lead in a project).
    func crew(project: Bool) -> (lead: String, others: [String])? { crew(project: project, room: currentID()) }
    // `fresh`: the user's own new message (AccountRule may move for twice the pace); a goal's resume or a TODO's run keeps the lead.
    func crew(project: Bool, room: UUID, fresh: Bool = true) -> (lead: String, others: [String])? {
        let ready = standingMembers(room: room)
        let config = configuration(of: room)
        // In a project Illuminati works with hands like the others (it leads by the same ranking, AutoPick.choose) and reviews;
        // a cloud member commits after it (it has no Git tools), so it leads only beside one.
        let able = ready.compactMap { id in model.accounts.first { $0.id == id } }
            .filter { !project || $0.isCloud || (ModelHub.isLocalAI($0) || $0.id == config.leadID) && ModelHub.localTools($0) }
        guard let lead = able.first(where: { $0.id == config.leadID })
                ?? AutoPick.choose(able, usage: model.latestUsage, lock: nil, current: config.lastSoloAccountID, rank: .resetPace, moment: fresh ? .newMessage : .continuing)
                ?? able.first else { return nil }
        let others = (project ? able.map(\.id) : ready).filter { $0 != lead.id }
        if project && (others.isEmpty || lead.isLocal && !able.contains { $0.isCloud }) { return nil }
        return (lead.id, others)
    }

    // The chat's own model and thinking for a call by `account` in this chat (the message box, mode 0): the model only
    // for the account it was picked for. Calls the chat makes for others (meetings, ask_ai) do not ask.
    func chatPicks(_ account: Account, room: UUID) -> (model: String?, effort: String?) {
        let config = configuration(of: room)
        guard config.mode == 0 else { return (nil, nil) }
        return (config.soloAccountID == account.id && ChatModelChoices.pictureModel(config.model) == nil ? config.model : nil, config.effort)
    }

    // The picture model this chat's messages go to: Illuminati alone, a picture model picked, mode 0.
    func picturePick(_ room: UUID) -> String? {
        let config = configuration(of: room)
        guard config.mode == 0, let id = config.soloAccountID,
              model.accounts.contains(where: { $0.id == id && ModelHub.isLocalAI($0) }) else { return nil }
        return ChatModelChoices.pictureModel(config.model)
    }

    // Illuminati when every cloud account is out, even when no model fits now (it answers with its smallest).
    // An entry of the old kind (one model) still answers: the one in memory, else the first. A two-Mac MLX model starts only
    // when it is asked by name, never on its own (ModelHub.localFallback).
    func lastResort(usage: [String: AIUsage], excluded: Set<String>) -> Account? { Self.lastResort(model, usage: usage, excluded: excluded) }
    static func lastResort(_ model: any ChatSettings, usage: [String: AIUsage], excluded: Set<String>) -> Account? {
        ModelHub.localFallback(model.accounts.filter { $0.isLocal && model.localEnabled && !excluded.contains($0.id)
            && usage[$0.id]?.needsLogin != true })
    }

    // The @ list: every account (Gemini too: it only never answers automatically), matching what was typed
    // after @ by name or by the AI's name in English or Korean. At most 9, numbered 1–9.
    func mentionCandidates() -> [Account] {
        guard let query = mentionQuery()?.lowercased() else { return [] }
        let list = Mentions.offered(model.accounts, lock: chat(currentID()).enterpriseLock, localEnabled: model.localEnabled)
            .filter { Mentions.matches($0, query: query, label: label($0)) }
        return Array(list.prefix(9))
    }
}

// One main-thread decision for a message. Only values travel to the worker.
// A sorted run still asks its judge later, before acquiring any project lock.
struct TurnPlan {
    enum Decision { case ready(TurnPlan), rejected(String) }

    let choice: Discussion.RunChoice
    let project: Bool
    let team: [Account]
    let meetingTeam: [Account]
    let crewLead: String?
    let pickedBy: PickSource
    let called: [String]
    let reviewers: [String]
    let localNote: String?

    struct Sorting {
        let judging: Bool
        let offered: [RouteChoice]
        let answerer: Account?
        let autoViews: Bool
        let autoAsked: Bool
        let autoTeam: [String]
        let opinionMembers: [String]
        let handLocal: String?
        let doers: [String]
        let checkers: [String]
        let autoReview: Bool
    }
    let sorting: Sorting

    var busyLead: [String] {
        Discussion.sortedLead(handLocal: sorting.handLocal, members: sorting.opinionMembers, team: team.map(\.id))
    }

    func participants(for route: RouteChoice) -> Discussion.SortedPlan {
        Discussion.sortedPlan(route, autoAsked: sorting.autoAsked, autoTeam: sorting.autoTeam,
                              opinionMembers: sorting.opinionMembers, team: team.map(\.id),
                              handLocal: sorting.handLocal, called: called)
    }

    // Read the target room, even if the user has a different chat open. No saves or worker registration here.
    static func select(_ host: Discussion, room id: UUID, question: String, mentioned: [String],
                       forced: RouteChoice?, todo: TodoItem?, appWork: Bool? = nil) -> Decision {
        let model = host.model, picks = host.picks
        let config = host.configuration(of: id)
        let plain = config.mode == 0
        // @ two local models in one message: they would load in turn (only one fits); the message stays in the box.
        if mentioned.filter({ name in model.accounts.contains { $0.id == name && $0.isLocal } }).count >= 2 {
            return .rejected(L("로컬 모델은 한 메시지에 하나만 부를 수 있어요. @ 로컬 모델을 하나만 남겨 주세요.",
                     "Only one local model can be called per message. Keep one @ local model."))
        }
        let project = host.conversation(id).workspace?.project != nil
        let pickedMembers = plain ? picks.memberIDs(room: id) : []
        let leadID = config.leadID
        let handLocal = plain && project ? ChatMembers.handPickedLocal(mentioned: mentioned, members: pickedMembers, leadID: leadID, accounts: model.accounts) : nil
        // Work the app started (RunPolicy.appWork); without it, a TODO's run.
        let todoRun = appWork ?? (todo != nil)
        let crew = plain && mentioned.isEmpty ? picks.crew(project: project, room: id, fresh: !todoRun && !ChatGoal.isResume(question)) : nil
        let members = crew.map { project ? [$0.lead] : [$0.lead] + $0.others } ?? []
        let localChecker = handLocal == nil ? nil : ChatMembers.localReviewer(members: pickedMembers, accounts: model.accounts,
            usage: model.latestUsage, lock: host.lock(of: id), off: picks.autoOff, automatic: !todoRun)
        // No members checked in a project chat (alone or with @ one AI): its work is reviewed like a TODO's, by an AI the app picks.
        let autoReview = plain && project && !todoRun && handLocal == nil && mentioned.count <= 1 && pickedMembers.isEmpty
        let autoCheckers = autoReview ? ChatMembers.autoReviewers(model.accounts, usage: model.latestUsage, picks: model.autoTeamPicks,
                                                           except: mentioned.first) { host.autoAllowed($0, room: id) } : []
        let reviewers = handLocal != nil ? localChecker.map { [$0.id] } ?? [] : project ? crew?.others ?? autoCheckers : []
        let called = handLocal.map { [$0] } ?? (mentioned.isEmpty ? members : mentioned)
        let autoMembers = plain && mentioned.isEmpty && pickedMembers.isEmpty
        // A TODO is already work. Only a user message can ask for a meeting or opinions in words.
        let meeting = plain && (forced == .meeting || (forced == nil && !todoRun && Route.asksMeeting(question)))
        // Asking several AIs in so many words ("2명 의견 줘") works in a plain chat too, with as many as asked for.
        let asked = !meeting && autoMembers && forced == nil && !todoRun ? Route.askedViewers(question) : nil
        let autoViews = asked != nil
        // Judged (Route.swift): a project chat's message with no way picked, no @ and no rule above that decided it.
        let judging = !meeting && plain && project && mentioned.isEmpty && !todoRun && forced == nil && !autoViews
        let autoAsked = autoMembers && !meeting && (forced == .all || autoViews || judging)
        let autoTeam = autoAsked
            ? MeetingRun.autoTeam(model.accounts, usage: model.latestUsage, most: asked ?? MeetingRun.most,
                                  picks: model.autoTeamPicks) { host.autoAllowed($0, room: id) }.map(\.id) : []
        let standing = plain && project && mentioned.isEmpty ? picks.standingMembers(room: id) : []
        let opinionLead = crew?.lead ?? standing.first { id in model.accounts.contains { $0.id == id && $0.isCloud } } ?? standing.first
        let opinionMembers = !mentioned.isEmpty ? mentioned : opinionLead.map { lead in [lead] + standing.filter { $0 != lead } } ?? []
        let doers = mentioned.isEmpty ? called : Array(mentioned.prefix(1))
        let checkers: [String]
        if handLocal != nil || mentioned.isEmpty { checkers = reviewers }
        else if mentioned.count >= 2 { checkers = Array(mentioned.dropFirst()) }
        else if autoReview { checkers = autoCheckers }
        else if project {
            checkers = pickedMembers.filter { member in
                member != mentioned[0] && model.accounts.contains { $0.id == member && $0.isCloud && host.permits($0, room: id) }
                && model.latestUsage[member]?.needsLogin != true && (model.latestUsage[member]?.leftNow ?? 50) > 0
            }
        } else { checkers = [] }
        // Who works and who checks, shown above the answer: "Work · Qwen works, Claude (auto) reviews".
        let localNote = handLocal.map { lead -> String in
            let name = { (accountID: String) in host.model.accounts.first { $0.id == accountID }.map(host.label) ?? accountID }
            let checker = localChecker.map { account in
                let automatic = !pickedMembers.contains(account.id) || (todo?.workers.map(host.onlyLocal) == true)
                return name(account.id) + (automatic ? L(" (자동)", " (auto)") : "")
            }
            return Discussion.routeNote(.work, by: nil, names: [name(lead)], reviewers: checker.map { [$0] } ?? [], forced: true)
                + (checker == nil ? L(" · 검수할 클라우드 AI 없음 → commit 안 함", " · no cloud AI to check → not committed") : "")
        }
        let team = called.isEmpty ? host.pickTeam(room: id) : called.compactMap { id in model.accounts.first { $0.id == id } }
        // What the judge may pick: a local lead answers alone or works; several views need two who can give them (or the
        // app's picks); a meeting needs AIs that can meet. Who answers is the judge offline (a large local model).
        let judgedMeeting = judging && handLocal == nil ? host.meetingMembers(room: id, mentioned: [], fallback: team) : []
        let offered: [RouteChoice] = [.one, .work] + (handLocal == nil && (autoMembers ? autoTeam.count >= 2 : opinionMembers.count >= 2) ? [.all] : [])
            + (judgedMeeting.isEmpty ? [] : [.meeting])
        let answerer = (handLocal ?? opinionLead ?? team.first?.id).flatMap { id in model.accounts.first { $0.id == id } }
        // A meeting (Meeting.swift): who meets, in a hidden chat of its own.
        let meetingTeam = meeting ? host.meetingMembers(room: id, mentioned: mentioned, fallback: team) : []
        if meeting && meetingTeam.isEmpty {
            return .rejected(autoMembers
                ? L("회의할 수 있는 AI가 없어요. 설정 → 채팅 → AI별 설정의 \"자동으로 부르기\"에서 로그인된 AI를 켜 주세요.",
                    "No AI can meet. Turn on a signed-in AI under \"Picked automatically\" in Settings → Chat → Settings by AI.")
                : L("회의할 수 있는 AI가 없어요. Claude·ChatGPT·Gemini 중 로그인된 AI를 참여시켜 주세요.", "No AI can meet. Add a signed-in Claude, ChatGPT or Gemini."))
        }
        guard !team.isEmpty || !meetingTeam.isEmpty else {
            return .rejected(L("답할 수 있는 AI가 없어요. 참여 AI를 켜고, 설정에서 로그인됐는지 확인해 주세요.", "No AI is available. Enable a participant and check its sign-in in Settings."))
        }
        let sorting = !meeting && (judging || (forced != nil && project && plain) || (forced == .all && autoMembers) || autoViews)
        // Two or more picked with @ in a project chat and no way picked: their opinions, read only, never work.
        let pickedOpinion = plain && project && mentioned.count >= 2 && forced == nil
        let choice = Discussion.runChoice(meeting: meeting, pickedOpinion: pickedOpinion, solo: plain, sorting: sorting, mode: config.mode)
        let options = Sorting(judging: judging, offered: offered, answerer: answerer, autoViews: autoViews,
                              autoAsked: autoAsked, autoTeam: autoTeam, opinionMembers: opinionMembers,
                              handLocal: handLocal, doers: doers, checkers: checkers, autoReview: autoReview)
        return .ready(TurnPlan(choice: choice, project: project, team: team, meetingTeam: meeting ? meetingTeam : judgedMeeting,
                               crewLead: crew?.lead, pickedBy: .lead(crew?.lead, set: leadID, local: handLocal),
                               called: called, reviewers: reviewers, localNote: localNote, sorting: options))
    }
}
