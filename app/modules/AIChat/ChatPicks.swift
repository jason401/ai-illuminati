import Foundation
import AIAccounts
import AIChatRecords
import AIRuntime

// Who answers and with which account and model (the message box's chips, the phone's lists, who answers next): reads only.
// Discussion makes one with its values of now each time (Discussion.picks); changing who answers stays with Discussion
// (configure). A chat's Enterprise lock comes from the chat itself (Enterprise.swift).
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
    func memberIDs(room: UUID) -> [String] {
        ChatMembers.migrated(configuration(of: room), accounts: model.accounts, lock: chat(room).enterpriseLock)
    }

    // Accounts the app may not pick by itself (Settings by AI, "Picked automatically"); picking one by hand still works.
    var autoOff: Set<String> { Self.autoOff(model) }
    static func autoOff(_ model: any ChatSettings) -> Set<String> { Set(model.accounts.filter { !Discussion.autoPicked($0, picks: model.autoTeamPicks) }.map(\.id)) }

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
