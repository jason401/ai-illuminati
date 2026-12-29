import Foundation
import AIAccounts
import AIModels

// The one rule for which account answers when the user left it on Auto (chat through AIChat's AutoPick since 2/5, Eye
// through CloudResolver from a later step). Callers pass only state: the accounts they may use (Enterprise lock, Auto
// off, login needed and failed accounts already left out), the readings, the account that answered last and whether this
// is a new user message or the same work going on. It reads no settings and starts nothing.
public enum AccountRule {
    public enum Why: Equatable {
        case kept      // the previous account still has enough left
        case doubled   // a new message, and the best account's pace is more than twice the previous one's
        case best      // no usable previous account: the best by pace (Enterprise first when close)
        case local     // no cloud account has enough left: this Mac's model, ready now
        case last      // nobody has enough: the most left of the two limits, above 0
    }

    public static let threshold = 10.0        // both limits keep this much (%) for the user's own share
    static let schoolWithin = 0.9             // an Enterprise account goes first within this share of the best pace
    static let minDays = 0.25                 // under 6 hours to the reset counts as 6 hours
    static let staleAfter: TimeInterval = 1800 // an older reading's reset time is not trusted (7 days)
    static let switchAbove = 2.0              // a new message moves to an account whose pace is more than this many times
    static let schoolBonus = 10.0             // when nobody has enough, an Enterprise account counts this many points more

    // What is left (0–100). A plan without that limit is not held back by it (100). No reading yet: 50.
    static func fiveHour(_ usage: AIUsage?, now: Date) -> Double {
        guard let usage else { return 50 }
        if let w = usage.fiveHour { return w.left(now: now) }
        return usage.weekly != nil ? 100 : 50
    }
    static func weekly(_ usage: AIUsage?, now: Date) -> Double {
        guard let usage else { return 50 }
        if let w = usage.weekly { return w.left(now: now) }
        return usage.fiveHour != nil ? 100 : 50
    }
    static func enough(_ usage: AIUsage?, now: Date) -> Bool {
        min(fiveHour(usage, now: now), weekly(usage, now: now)) >= threshold
    }

    // An account the user picked by hand has no 10% floor, only this: a limit at 0% stops it before it runs. Returns when
    // the used-up window resets (both at 0: the later one, which is when it can answer again). No reading, a reading older
    // than `staleAfter`, a reset already past or not known: nil, so the account is tried.
    public static func spent(_ usage: AIUsage?, now: Date = Date()) -> (resets: Date, weekly: Bool)? {
        guard let usage, usage.checkedAt.map({ now.timeIntervalSince($0) < staleAfter }) ?? true else { return nil }
        let out = [(usage.fiveHour, false), (usage.weekly, true)].compactMap { window, weekly -> (resets: Date, weekly: Bool)? in
            guard let window, window.left(now: now) <= 0, let reset = window.resetsAt, reset > now else { return nil }
            return (reset, weekly)
        }
        return out.max { $0.resets < $1.resets }
    }

    // %p of the weekly limit above `threshold` per day to its reset, so the account that resets soon spends what it would
    // otherwise throw away first. A 5-hour window but no weekly one (e.g. Claude Enterprise): 100% for one day (90). No
    // reset time, a reset already past (left() is 100% again) or a reading older than `staleAfter`: 7 days.
    public static func pace(_ usage: AIUsage?, now: Date) -> Double {
        if let usage, usage.weekly == nil, usage.fiveHour != nil { return 100 - threshold }
        var days = 7.0
        if let reset = usage?.weekly?.resetsAt, reset > now,
           usage?.checkedAt.map({ now.timeIntervalSince($0) < staleAfter }) ?? true {
            days = max(reset.timeIntervalSince(now) / 86400, minDays)
        }
        return (weekly(usage, now: now) - threshold) / days
    }

    // The previous account stays while it has enough left: always within the same work (`continuing`), and on a new
    // message unless the best one's pace is more than twice its own. Otherwise the best by pace among those with enough
    // (Enterprise when within 90% of the best; ties: the most 5-hour left). None: this Mac's model when it fits now, else
    // the most left of the two limits above 0 (Enterprise +`schoolBonus`). This Mac's model is never kept, so the cloud takes over
    // again once an account has enough.
    public static func pick(_ candidates: [Account], usage: [String: AIUsage], previous: String?, moment: PickMoment,
                            now: Date = Date(), localReady: (Account) -> Bool = ModelHub.localReady) -> (account: Account, why: Why)? {
        let local = candidates.first(where: ModelHub.isLocalAI), list = candidates.filter { !ModelHub.isLocalAI($0) }
        func score(_ a: Account) -> (Double, Double) { (pace(usage[a.id], now: now), fiveHour(usage[a.id], now: now)) }
        let ready = list.filter { enough(usage[$0.id], now: now) }
        var best: Account?
        if let top = ready.map({ score($0).0 }).max() {
            let school = ready.filter { $0.isSchool && score($0).0 + 1e-9 >= top * schoolWithin }
            best = (school.isEmpty ? ready : school).max { score($0) < score($1) }
        }
        if let previous, let keep = ready.first(where: { $0.id == previous }) {
            guard moment == .newMessage, let best, best.id != keep.id, score(best).0 > score(keep).0 * switchAbove else { return (keep, .kept) }
            return (best, .doubled)
        }
        if let best { return (best, .best) }
        if let local, localReady(local) { return (local, .local) }
        func least(_ a: Account) -> Double { min(fiveHour(usage[a.id], now: now), weekly(usage[a.id], now: now)) }
        func bonus(_ a: Account) -> Double { a.isSchool ? schoolBonus : 0 }
        return list.filter { least($0) > 0 }.max { least($0) + bonus($0) < least($1) + bonus($1) }.map { ($0, .last) }
    }
}
