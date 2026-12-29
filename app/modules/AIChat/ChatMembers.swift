import Foundation
import AIAccounts
import AIRuntime

// Who a chat's members are and who reviews, worked out from its settings and the accounts (no chat state).
enum ChatMembers {
    // Older chats: the one account picked by hand, and with review on, the reviewer as a second member (the one
    // picked, else the first account of the other kind). Accounts no longer here, or not allowed in an Enterprise chat, drop out.
    static func migrated(_ config: ChatConfiguration, accounts: [Account], lock: EnterpriseLock?) -> [String] {
        let accounts = accounts.filter { Enterprise.permits($0, lock: lock) }
        var ids = config.memberIDs ?? config.soloAccountID.map { [$0] } ?? []
        if config.memberIDs == nil && config.peerReview == true {
            let worker = accounts.first { $0.id == (config.soloAccountID ?? config.lastSoloAccountID) }
                ?? AutoPick.candidates(accounts, usage: [:], lock: nil).first
            let peer = config.peerAccountID.flatMap { id in accounts.first { $0.id == id && $0.id != worker?.id } }
                ?? accounts.first { $0.isCloud && $0.provider != worker?.provider }
            ids = [worker?.id, peer?.id].compactMap { $0 }
        }
        var seen = Set<String>()
        return oneLocal(ids.filter { id in accounts.contains { $0.id == id } && seen.insert(id).inserted }, accounts: accounts, prefer: config.leadID)
    }

    // At most one model on this Mac per chat: only one fits in memory, and two would load in turn for every message.
    // Keeps `prefer` if it is a local one among them (an older chat's local lead), else the first local; cloud AIs stay.
    static func oneLocal(_ ids: [String], accounts: [Account], prefer: String? = nil) -> [String] {
        let local = Set(accounts.filter { $0.isLocal }.map(\.id))
        let kept = prefer.flatMap { local.contains($0) && ids.contains($0) ? $0 : nil } ?? ids.first { local.contains($0) }
        return ids.filter { !local.contains($0) || $0 == kept }
    }

    // Checked cloud accounts take priority. A TODO uses its own usage thresholds when its crew is formed.
    static func localReviewer(members: [String], accounts: [Account], usage: [String: AIUsage], lock: EnterpriseLock?,
                              off: Set<String>, automatic: Bool = true, purpose: AutoPick.Purpose = .chat) -> Account? {
        let cloud = accounts.filter { $0.isCloud }
        func pick(_ pool: [Account]) -> Account? {
            if purpose == .todo { return AutoPick.todoCrew(pool, usage: usage, lock: lock, allowed: [])?.lead }
            return AutoPick.choose(pool, usage: usage, lock: lock, current: nil)
        }
        return pick(cloud.filter { members.contains($0.id) })
            ?? (automatic ? pick(cloud.filter { !off.contains($0.id) }) : nil)
    }
    // Members left automatic in a project chat: the app picks the reviewer as it does for a TODO (AutoPick.todoCrew), from
    // the AIs picked for automatic teams, allowed here, signed in and with a chat's share left. When the answer changed the
    // project, Peer.choose takes one of another kind than the AI that worked (the worker is not known before it runs).
    static func autoReviewers(_ accounts: [Account], usage: [String: AIUsage], picks: [String: Bool], except: String? = nil,
                              allowed: (Account) -> Bool) -> [String] {
        accounts.filter { $0.isCloud && $0.id != except && Discussion.autoPicked($0, picks: picks) && allowed($0)
            && usage[$0.id]?.needsLogin != true && AutoPick.enough(usage[$0.id], purpose: .chat) }.map(\.id)
    }
    // A single @ overrides the room's picks. With no @, use the only member or the assigned lead.
    static func handPickedLocal(mentioned: [String], members: [String], leadID: String? = nil, accounts: [Account]) -> String? {
        let picks = mentioned.isEmpty ? members : mentioned
        let picked = picks.count == 1 ? picks.first : mentioned.isEmpty ? leadID.flatMap { picks.contains($0) ? $0 : nil } : nil
        return accounts.first { $0.id == picked && $0.isLocal }?.id
    }
}
