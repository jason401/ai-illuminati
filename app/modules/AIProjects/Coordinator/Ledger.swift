import Foundation

// A project coordinator's plan and its record (docs/COORDINATOR.md): the goal the user set, the steps with their state, why
// the plan changed and what happened. One per project, kept outside the repository (LedgerStore). Steps change state only
// through `move`, so a step never skips a check (a done step had a review, a running step is never handed out twice).
public struct Ledger: Codable, Equatable {
    public var version = 1
    public var project: String                // ProjectBinding.groupKey
    public var room: UUID                     // the coordinator chat
    public var goal: String
    public var doneWhen: [String]
    public var steps: [LedgerStep] = []
    public var decisions: [LedgerDecision] = []
    public var events: [LedgerEvent] = []
    var history: [LedgerArchive] = []
    private var lastArchivedStep: Int?       // survives even if the last numbered goal ages out of history
    // Written before an external operation. A restart must reconcile it, never repeat it.
    public var pendingOperation: String?
    public var paused: String?                // why it stopped (no progress, waiting after two failures); nil: going on
    public var updated = Date()

    public static let mostDecisions = 200, mostEvents = 500
    static let mostHistory = 50
    public static let mostAttempts = 2        // a step that failed this often is not handed out again
    public static let mostRunning = 9         // agents at once (each in its own work tree; the answering places limit it first)
    static let mainScope = ["*"]       // a main step's scope: every path, so it overlaps every other step

    public init(project: String, room: UUID, goal: String = "", doneWhen: [String] = []) {
        self.project = project; self.room = room; self.goal = goal; self.doneWhen = doneWhen
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        project = try c.decode(String.self, forKey: .project)
        room = try c.decode(UUID.self, forKey: .room)
        goal = try c.decode(String.self, forKey: .goal)
        doneWhen = try c.decode([String].self, forKey: .doneWhen)
        steps = try c.decode([LedgerStep].self, forKey: .steps)
        decisions = try c.decode([LedgerDecision].self, forKey: .decisions)
        events = try c.decode([LedgerEvent].self, forKey: .events)
        history = try c.decodeIfPresent([LedgerArchive].self, forKey: .history) ?? []
        lastArchivedStep = try c.decodeIfPresent(Int.self, forKey: .lastArchivedStep)
        pendingOperation = try c.decodeIfPresent(String.self, forKey: .pendingOperation)
        paused = try c.decodeIfPresent(String.self, forKey: .paused)
        updated = try c.decode(Date.self, forKey: .updated)
    }

    public func step(_ id: String) -> LedgerStep? { steps.first { $0.id == id } }
    var hasPlan: Bool { !goal.isEmpty || !doneWhen.isEmpty || !steps.isEmpty }
    private var lastStepNumber: Int {
        let archived = lastArchivedStep ?? history.flatMap(\.steps).compactMap { Int($0.id.dropFirst()) }.max() ?? 0
        return max(archived, steps.compactMap { Int($0.id.dropFirst()) }.max() ?? 0)
    }
    public var nextStepID: String { "S\(lastStepNumber + 1)" }

    mutating func record(_ decision: LedgerDecision) {
        if let last = decisions.last, last.what == decision.what && last.why == decision.why { return }
        decisions.append(decision)
    }

    // Ship has already checked that every step is done or dropped. Keep events for the next wake.
    mutating func archiveShipped(_ sha: String, removedTrees: Set<String> = []) {
        guard hasPlan else { return }
        lastArchivedStep = lastStepNumber
        let archived = steps.map { LedgerArchive.Step($0, removed: removedTrees.contains($0.id)) }
        history.append(LedgerArchive(goal: goal, doneWhen: doneWhen, steps: archived,
                                     shipped: sha, date: Date(), decisions: decisions))
        goal = ""; doneWhen = []; steps = []; decisions = []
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
        var lines = ["# Coordinator plan", "", "Goal: " + (goal.isEmpty ? "-" : cell(goal))]
        for (n, done) in doneWhen.enumerated() { lines.append("- done when \(n + 1): " + cell(done)) }
        if let paused { lines += ["", "**Paused:** " + cell(paused)] }
        lines += ["", "| Step | State | Title | Scope | Attempts | Commit | Last failure |", "|---|---|---|---|---|---|---|"]
        for s in steps {
            lines.append("| \(s.id) | \(s.state.rawValue)\(s.stopping ? " (stopping)" : "") | \(cell(s.title)) | \(cell(s.scope.joined(separator: ", "))) | \(s.attempts) | \(s.commit.map { String($0.prefix(7)) } ?? "") | \(cell(String((s.lastFailure ?? "").prefix(120)))) |")
        }
        lines += ["", "## Recent decisions", ""]
        let iso = ISO8601DateFormatter()
        for d in decisions.suffix(10).reversed() { lines.append("- \(iso.string(from: d.at)) (\(d.by)) \(cell(d.what)) — \(cell(d.why))") }
        if !history.isEmpty {
            lines += ["", "## History", ""]
            for item in history.suffix(10).reversed() {
                lines.append("- \(iso.string(from: item.date)) · \(item.shipped.prefix(9)) · \(cell(String(item.goal.prefix(120)))) (\(item.steps.count) steps)")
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
    let goal: String, doneWhen: [String], steps: [Step]
    let shipped: String, date: Date, decisions: [LedgerDecision]
}

public enum StepState: String, Codable, CaseIterable { case planned, running, review, done, failed, dropped }

public struct LedgerStep: Codable, Equatable, Identifiable {
    public var id: String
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

    public init(id: String, title: String, brief: String, scope: [String], review: Bool = false, main: Bool = false) {
        self.id = id; self.title = title; self.brief = brief; self.scope = main ? Ledger.mainScope : scope; self.review = review
        self.main = main ? true : nil
    }
}

public struct LedgerDecision: Codable, Equatable {
    public var at: Date
    public var by: String                     // "user" or the coordinator's name
    public var what: String
    public var why: String
    public init(at: Date = Date(), by: String, what: String, why: String) { self.at = at; self.by = by; self.what = what; self.why = why }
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
