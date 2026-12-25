import Foundation
import AIAccounts

// One usage window (5 hours or 7 days) as the AI's own service reports it.
public struct UsageWindow {
    var usedPercent: Double
    public var resetsAt: Date?

    // If the reset time has already passed, the window started over: nothing is used.
    func used(now: Date = Date()) -> Double {
        if let r = resetsAt, r <= now { return 0 }
        return min(max(usedPercent, 0), 100)
    }
    public func left(now: Date = Date()) -> Double { 100 - used(now: now) }
}

public struct AIUsage {
    public let name: String
    public var account: Account?
    public var fiveHour: UsageWindow?
    public var weekly: UsageWindow?
    public internal(set) var checkedAt: Date?   // when the numbers were measured (AutoPick: an old reading keeps the 10% bar)
    public var detail: String?       // e.g. "me@example.com · plus"
    public var note: String?         // why there are no numbers, shown in the menu
    public var extras: [String] = [] // more limits, already worded for the menu
    public var needsLogin = false

    init(name: String, account: Account? = nil) {
        self.name = name
        self.account = account
    }

    // What actually limits you right now: the smaller of the two "left" values.
    public var leftNow: Double? {
        let values = [fiveHour, weekly].compactMap { $0?.left() }
        return values.min()
    }
}
