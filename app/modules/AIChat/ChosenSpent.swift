import Foundation
import AIAccounts
import AILocalization
import AIRuntime

// Who named the account a turn runs on. `.user`: @, one checked, the lead set by hand: it goes on as it is and only a limit at
// 0% stops it (ChosenSpent). `.app`: the lead the app picked among the checked members: like Auto (AccountRule), it hands over
// before a goal's next step under 10% and when it is out, but only to another of those members.
enum PickSource {
    case user, app

    // A crew's lead: the app's unless the user set it (leadID) or it is a local model picked by hand (ChatMembers.handPickedLocal).
    static func lead(_ lead: String?, set leadID: String?, local: String?) -> PickSource {
        lead != nil && lead != leadID && local == nil ? .app : .user
    }
}

// Auto 4/5: an account the user picked by hand (one checked, @, a lead set by hand) has no 10% floor, only this: with a limit
// at 0% (AccountRule.spent) it does not run and no other account stands in, since the user chose that one. The turn ends with
// a note saying when it resets, not a failure (no Try again, not in the Inbox's failed list).
enum ChosenSpent {
    // That account and when it resets, else nil. Auto's accounts keep their own 10% rule; one the chat may not use (Enterprise)
    // goes to Auto anyway.
    static func check(_ accountID: String?, accounts: [Account], usage: [String: AIUsage], lock: EnterpriseLock?,
                      now: Date = Date()) -> (account: Account, resets: Date, weekly: Bool)? {
        guard let accountID, let account = accounts.first(where: { $0.id == accountID }), account.isCloud,
              Enterprise.permits(account, lock: lock), let spent = AccountRule.spent(usage[accountID], now: now) else { return nil }
        return (account, spent.resets, spent.weekly)
    }

    static func note(_ name: String, resets: Date, weekly: Bool) -> String {
        let time = ChatTime.stamp(resets)
        return weekly ? L("\(name)은 주간 한도를 다 썼어요. \(time)에 풀려요. Auto로 바꾸거나 다른 AI를 고르세요.",
                          "\(name) has used its weekly limit. It resets at \(time). Switch to Auto or pick another AI.")
                      : L("\(name)은 5시간 한도를 다 썼어요. \(time)에 풀려요. Auto로 바꾸거나 다른 AI를 고르세요.",
                          "\(name) has used its 5-hour limit. It resets at \(time). Switch to Auto or pick another AI.")
    }
}
