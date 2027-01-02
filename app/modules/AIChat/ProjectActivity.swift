import Foundation
import AILocalization

// What a project's blank rooms still have to do, over an order's whole life: created, waiting on `after`, folder being
// made, agent working, result, coordinator woken. The app's one answer to "is anyone working here?" besides the chats
// answering now, so the Updater does not restart the app between those steps (OpenRooms.activity).
// The coordinator is never counted as answering: its own turn is in runningRooms as any chat's.
public struct ProjectActivity: Equatable {
    /// Agents working in their seat chats (these seats are in runningRooms too).
    public var agents = 0
    /// Orders waiting for the orders in their `after`.
    public var waiting = 0
    /// Agents whose folder is being made (git worktree add) or checked, before their turn starts.
    public var folders = 0
    /// Coordinators to be woken: grouping close results, waiting for a busy turn, or tried again shortly.
    public var wakes = 0
    /// Ended orders the coordinator has not read yet.
    public var results = 0
    /// Copies the app is checking, testing or merging into main by itself, or has in line for it (OpenRooms.mergeJobs).
    public var merges = 0
    // For the sidebar and the phone only, in neither total nor summary: orders not ended (each is in waiting, folders or
    // agents as well), and ended ones the coordinator has not read that the user has not opened either ("결과 도착").
    var orders = 0, arrived = 0

    public init(agents: Int = 0, waiting: Int = 0, folders: Int = 0, wakes: Int = 0, results: Int = 0, merges: Int = 0) {
        self.agents = agents; self.waiting = waiting; self.folders = folders; self.wakes = wakes; self.results = results; self.merges = merges
    }
    public var total: Int { agents + waiting + folders + wakes + results + merges }
    public var isEmpty: Bool { total == 0 }
    public static func + (a: ProjectActivity, b: ProjectActivity) -> ProjectActivity {
        var sum = ProjectActivity(agents: a.agents + b.agents, waiting: a.waiting + b.waiting, folders: a.folders + b.folders, wakes: a.wakes + b.wakes, results: a.results + b.results, merges: a.merges + b.merges)
        sum.orders = a.orders + b.orders; sum.arrived = a.arrived + b.arrived
        return sum
    }
    /// Nothing at all to show, not even an arrived result.
    var none: Bool { self == ProjectActivity() }
    /// The first part of the summary, for a narrow row: "Agent 3".
    var headline: String { summary.components(separatedBy: " · ").first ?? "" }
    /// A coordinator's line: "지시 2개 진행 중 · Agent 3".
    var line: String {
        [orders > 0 ? L("지시 \(orders)개 진행 중", "\(orders) order\(orders == 1 ? "" : "s") in progress") : "", summary].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    /// A coordinator row's subtitle on the phone: "지시 2개 진행 중 · 결과 도착 1", matching the Mac sidebar's wording and values.
    var subtitle: String {
        [orders > 0 ? L("지시 \(orders)개 진행 중", "\(orders) order\(orders == 1 ? "" : "s") in progress") : "",
         arrived > 0 ? L("결과 도착 \(arrived)", "\(arrived) result\(arrived == 1 ? "" : "s") in") : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    /// "Agent 2 · 폴더 준비 1 · 결과 처리 대기 1"; empty when nothing is left.
    public var summary: String {
        [(agents, L("Agent \(agents)", "Agents \(agents)")), (waiting, L("순서 대기 \(waiting)", "Waiting \(waiting)")),
         (folders, L("폴더 준비 \(folders)", "Preparing folders \(folders)")), (wakes, L("코디네이터 깨우기 \(wakes)", "Coordinator wake \(wakes)")),
         (results, L("결과 처리 대기 \(results)", "Results to read \(results)")),
         (merges, L("자동 merge \(merges)", "Auto merge \(merges)"))].filter { $0.0 > 0 }.map(\.1).joined(separator: " · ")
    }
    /// Blank-room work in these chats by project (its groupKey); projects with none are left out. Main thread.
    public static func all(in chats: Discussion) -> [String: ProjectActivity] { chats.openRooms.activity() }
}
