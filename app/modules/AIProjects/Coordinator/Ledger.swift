import Foundation

public struct WorkItem: Codable, Equatable, Identifiable {
    public enum State: String, Codable { case active, shipping, shipped, dropped }
    public let id: String
    public internal(set) var goal: String
    public internal(set) var doneWhen: [String]
    public internal(set) var state: State = .active
    public let created: Date
}

// A project coordinator's plan and its record (docs/COORDINATOR.md): the goal the user set, the steps with their state, why
// the plan changed and what happened. One per project, kept outside the repository (LedgerStore). Steps change state only
// through `move`, so a step never skips a check (a done step had a review, a running step is never handed out twice).
public struct Ledger: Codable, Equatable {
    public var version = 2
    public var project: String                // ProjectBinding.groupKey
    public var room: UUID                     // the coordinator chat
    public var items: [WorkItem] = []
    private var lastArchivedItem: Int?
    // Read-only compatibility for single-item clients. Never choose between goals.
    public var goal: String { items.count == 1 ? items[0].goal : "" }
    public var steps: [LedgerStep] = []
    public var decisions: [LedgerDecision] = []
    public var events: [LedgerEvent] = []
    var history: [LedgerArchive] = []
    private var lastArchivedStep: Int?       // survives even if the last numbered goal ages out of history
    // Written before an external operation. A restart must reconcile it, never repeat it.
    public var pendingOperation: String? {
        didSet {
            // Also handles a user clearing an interrupted gate after checking Git.
            if pendingOperation == nil {
                for i in items.indices where items[i].state == .shipping { items[i].state = .active }
            }
        }
    }
    public var paused: String?                // why it stopped (no progress, waiting after two failures); nil: going on
    public var updated = Date()

    public static let mostDecisions = 200, mostEvents = 500
    static let mostHistory = 50
    public static let mostAttempts = 2        // a step that failed this often is not handed out again
    public static let mostRunning = 9         // agents at once (each in its own work tree; the answering places limit it first)
    static let mainScope = ["*"]       // a main step's scope: every path, so it overlaps every other step
    static let mostScopeRequests = 3   // request_scope widenings a step may get (CoordinatorLink.widen)

    public init(project: String, room: UUID, goal: String = "", doneWhen: [String] = []) {
        self.project = project; self.room = room
        if !goal.isEmpty || !doneWhen.isEmpty { addItem(goal: goal, doneWhen: doneWhen) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let source = try c.decode(Int.self, forKey: .version)
        guard source == 1 || source == version else { throw ProjectError.make("Unknown ledger version.") }
        project = try c.decode(String.self, forKey: .project)
        room = try c.decode(UUID.self, forKey: .room)
        steps = try c.decode([LedgerStep].self, forKey: .steps)
        decisions = try c.decode([LedgerDecision].self, forKey: .decisions)
        events = try c.decode([LedgerEvent].self, forKey: .events)
        history = try c.decodeIfPresent([LedgerArchive].self, forKey: .history) ?? []
        lastArchivedStep = try c.decodeIfPresent(Int.self, forKey: .lastArchivedStep)
        pendingOperation = try c.decodeIfPresent(String.self, forKey: .pendingOperation)
        paused = try c.decodeIfPresent(String.self, forKey: .paused)
        updated = try c.decode(Date.self, forKey: .updated)
        if source == 1 {
            enum Legacy: CodingKey { case goal, doneWhen }
            let old = try decoder.container(keyedBy: Legacy.self)
            let goal = try old.decode(String.self, forKey: .goal)
            let criteria = try old.decode([String].self, forKey: .doneWhen)
            // Older plans could have steps before a goal was set. Keep those agents reachable too.
            if !goal.isEmpty || !criteria.isEmpty || !steps.isEmpty {
                items = [WorkItem(id: "W1", goal: goal, doneWhen: criteria, created: updated)]
                for i in steps.indices { steps[i].item = "W1" }
                for i in decisions.indices { decisions[i].item = "W1" }
            }
        } else {
            items = try c.decode([WorkItem].self, forKey: .items)
            lastArchivedItem = try c.decodeIfPresent(Int.self, forKey: .lastArchivedItem)
        }
        try validate()
    }

    func validate() throws {
        let owners = Set(items.map(\.id))
        let ids = steps.map(\.id) + history.flatMap { $0.steps.map(\.id) }
        guard owners.count == items.count, !owners.contains(""), Set(ids).count == ids.count,
              items.allSatisfy({ $0.state == .active || $0.state == .shipping }),
              steps.allSatisfy({ owners.contains($0.item) }) else {
            throw ProjectError.make("Invalid work item or step identity.")
        }
    }

    public func step(_ id: String) -> LedgerStep? { steps.first { $0.id == id } }
    public func anyStep(_ id: String) -> StepState? { stepSummary(id)?.state }
    public func stepSummary(_ id: String) -> (title: String, state: StepState)? {
        if let current = step(id) { return (current.title, current.state) }
        for item in history.reversed() {
            if let archived = item.steps.first(where: { $0.id == id }) { return (archived.title, archived.state) }
        }
        return nil
    }
    var hasPlan: Bool { !items.isEmpty }
    @discardableResult
    mutating func addItem(goal: String, doneWhen: [String] = []) -> String {
        let number = max(lastArchivedItem ?? 0, items.compactMap { Int($0.id.dropFirst()) }.max() ?? 0) + 1
        let id = "W\(number)"
        items.append(WorkItem(id: id, goal: goal, doneWhen: doneWhen, created: Date()))
        return id
    }
    private var lastStepNumber: Int {
        let archived = lastArchivedStep ?? history.flatMap(\.steps).compactMap { Int($0.id.dropFirst()) }.max() ?? 0
        return max(archived, steps.compactMap { Int($0.id.dropFirst()) }.max() ?? 0)
    }
    public var nextStepID: String { "S\(lastStepNumber + 1)" }

    mutating func record(_ decision: LedgerDecision) {
        if let last = decisions.last, last.item == decision.item && last.what == decision.what && last.why == decision.why { return }
        decisions.append(decision)
    }

    // Keep events for the next wake. A cancelled item has no pushed SHA and keeps its work trees.
    mutating func archive(item id: String, sha: String?, removedTrees: Set<String> = []) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items.remove(at: i)
        lastArchivedItem = max(lastArchivedItem ?? 0, Int(id.dropFirst()) ?? 0)
        lastArchivedStep = lastStepNumber
        let archived = steps.filter { $0.item == id }.map { LedgerArchive.Step($0, removed: removedTrees.contains($0.id)) }
        history.append(LedgerArchive(id: id, created: item.created, state: sha == nil ? .dropped : .shipped, goal: item.goal,
                                     doneWhen: item.doneWhen, steps: archived, shipped: sha, date: Date(),
                                     decisions: decisions.filter { $0.item == id }))
        steps.removeAll { $0.item == id }
        decisions.removeAll { $0.item == id }
    }

    public static func allowed(_ from: StepState, _ to: StepState) -> Bool {
        switch (from, to) {
        case (.planned, .running): return true
        case (.running, .review), (.running, .failed), (.running, .planned): return true   // planned: usage limit or a busy project
        case (.review, .done), (.review, .planned): return true                             // planned: asked to fix it
        case (.failed, .planned): return true                                               // handed out again
        case (.planned, .dropped), (.failed, .dropped): return true
        default: return false
        }
    }

    // The one way a step's state changes.
    public mutating func move(_ id: String, to state: StepState) throws {
        guard let i = steps.firstIndex(where: { $0.id == id }) else { throw ProjectError.make("No step \(id) in the plan.") }
        let from = steps[i].state
        guard Self.allowed(from, state) else { throw ProjectError.make("Step \(id) cannot go from \(from.rawValue) to \(state.rawValue).") }
        steps[i].state = state
        if state != .running { steps[i].stopping = false }
    }

    // LedgerStore writes older entries as JSON lines.
    mutating func trim(priorNotes: Int) -> (decisions: [LedgerDecision], events: [LedgerEvent], history: [LedgerArchive]) {
        let oldHistory = Array(history.dropLast(Self.mostHistory))
        let oldDecisions = Array(decisions.prefix(max(hasPlan ? priorNotes : 0, decisions.count - Self.mostDecisions)))
        let oldEvents = events.count > Self.mostEvents ? Array(events.prefix(events.count - Self.mostEvents)) : []
        decisions.removeFirst(oldDecisions.count); events.removeFirst(oldEvents.count)
        history.removeFirst(oldHistory.count)
        return (oldDecisions, oldEvents, oldHistory)
    }

    // ledger.md: the same plan for a person to read.
    public var markdown: String {
        func cell(_ text: String) -> String { text.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }
        var lines = ["# Coordinator plan"]
        if let paused { lines += ["", "**Paused:** " + cell(paused)] }
        for item in items {
            lines += ["", "## \(item.id) · \(cell(item.goal)) (\(item.state.rawValue))"]
            for (n, done) in item.doneWhen.enumerated() { lines.append("- done when \(n + 1): " + cell(done)) }
            lines += ["", "| Step | State | Title | Scope | Attempts | Commit | Last failure |", "|---|---|---|---|---|---|---|"]
            for s in steps where s.item == item.id {
                lines.append("| \(s.id) | \(s.state.rawValue)\(s.stopping ? " (stopping)" : "") | \(cell(s.title)) | \(cell(s.scope.joined(separator: ", "))) | \(s.attempts) | \(s.commit.map { String($0.prefix(7)) } ?? "") | \(cell(String((s.lastFailure ?? "").prefix(120)))) |")
            }
        }
        lines += ["", "## Recent decisions", ""]
        let iso = ISO8601DateFormatter()
        for d in decisions.suffix(10).reversed() { lines.append("- \(iso.string(from: d.at)) [\(d.item ?? "-")] (\(d.by)) \(cell(d.what)) — \(cell(d.why))") }
        if !history.isEmpty {
            lines += ["", "## History", ""]
            for item in history.suffix(10).reversed() {
                lines.append("- \(iso.string(from: item.date)) · \(item.id ?? "-") · \(item.shipped.map { String($0.prefix(9)) } ?? "dropped") · \(cell(String(item.goal.prefix(120)))) (\(item.steps.count) steps)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

struct LedgerArchive: Codable, Equatable {
    struct Step: Codable, Equatable {
        let id: String, title: String, commit: String?, merged: String?
        let state: StepState
        let tree: SubWork.Tree?     // a dropped branch with unmerged work, or cleanup failed
        init(_ step: LedgerStep, removed: Bool) {
            id = step.id; title = step.title; commit = step.commit; merged = step.merged; state = step.state
            tree = removed ? nil : step.tree
        }
    }
    let id: String?, created: Date?, state: WorkItem.State?    // absent in v1 history
    let goal: String, doneWhen: [String], steps: [Step]
    let shipped: String?, date: Date, decisions: [LedgerDecision]
}

public enum StepState: String, Codable, CaseIterable { case planned, running, review, done, failed, dropped }

public struct LedgerStep: Codable, Equatable, Identifiable {
    public var id: String
    public var item: String
    public var title: String
    public var brief: String
    public var scope: [String]                // paths, folders ending in /, globs (SubWork.owns)
    public internal(set) var state: StepState = .planned   // only Ledger.move changes it
    public var run: UUID?
    public var room: UUID?                    // the agent chat
    public var base: String?                  // HEAD when it was handed out
    public var commit: String?
    public var attempts = 0
    public var lastFailure: String?
    public var report: AgentReport?
    public var review = false                 // a reviewer of another company checks the agent's work
    public var stopping = false               // agent_stop asked; running until the turn is seen to end
    public var dispatchedAt: Date?
    public var tree: SubWork.Tree?            // its own work tree and branch (stage 5); nil: an older step on the main work tree
    public var merged: String?                // the main HEAD after `merge` took it in
    public var conflicts: [String]?           // its last merge found these against main: main goes into its tree before it runs again
    // Works in the main work tree itself (no work tree of its own): finishing uncommitted work left there, a small fix. Its
    // scope is the whole repository (Ledger.mainScope), so it runs alone; done once its commit is on main (merge).
    public var main: Bool?
    var onMain: Bool { main == true }
    // Paths its agent added with request_scope (each one also in `scope`), counted against Ledger.mostScopeRequests. nil: none.
    var scopeRequests: Int?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        item = try c.decodeIfPresent(String.self, forKey: .item) ?? ""   // assigned by the v1 migration
        title = try c.decode(String.self, forKey: .title)
        brief = try c.decode(String.self, forKey: .brief)
        scope = try c.decode([String].self, forKey: .scope)
        state = try c.decode(StepState.self, forKey: .state)
        run = try c.decodeIfPresent(UUID.self, forKey: .run)
        room = try c.decodeIfPresent(UUID.self, forKey: .room)
        base = try c.decodeIfPresent(String.self, forKey: .base)
        commit = try c.decodeIfPresent(String.self, forKey: .commit)
        attempts = try c.decode(Int.self, forKey: .attempts)
        lastFailure = try c.decodeIfPresent(String.self, forKey: .lastFailure)
        report = try c.decodeIfPresent(AgentReport.self, forKey: .report)
        review = try c.decode(Bool.self, forKey: .review)
        stopping = try c.decode(Bool.self, forKey: .stopping)
        dispatchedAt = try c.decodeIfPresent(Date.self, forKey: .dispatchedAt)
        tree = try c.decodeIfPresent(SubWork.Tree.self, forKey: .tree)
        merged = try c.decodeIfPresent(String.self, forKey: .merged)
        conflicts = try c.decodeIfPresent([String].self, forKey: .conflicts)
        main = try c.decodeIfPresent(Bool.self, forKey: .main)
        scopeRequests = try c.decodeIfPresent(Int.self, forKey: .scopeRequests)
    }

    public init(id: String, item: String = "W1", title: String, brief: String, scope: [String], review: Bool = false, main: Bool = false) {
        self.id = id; self.item = item; self.title = title; self.brief = brief; self.scope = main ? Ledger.mainScope : scope; self.review = review
        self.main = main ? true : nil
    }
}

public struct LedgerDecision: Codable, Equatable {
    public internal(set) var item: String?    // nil for conversation notes
    public var at: Date
    public var by: String                     // "user" or the coordinator's name
    public var what: String
    public var why: String
    public init(at: Date = Date(), item: String? = nil, by: String, what: String, why: String) { self.item = item; self.at = at; self.by = by; self.what = what; self.why = why }
}

public struct LedgerEvent: Codable, Equatable {
    public enum Kind: String, Codable { case user, dispatch, report, lost, stop, gate, wait }
    public var at: Date
    public var kind: Kind
    public var step: String?
    public var run: UUID?
    public var text: String
    public var seen = false                   // the coordinator's prompt showed it
    public init(at: Date = Date(), kind: Kind, step: String? = nil, run: UUID? = nil, text: String, seen: Bool = false) {
        self.at = at; self.kind = kind; self.step = step; self.run = run; self.text = text; self.seen = seen
    }
}
