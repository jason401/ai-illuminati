import Foundation
import AIAccounts
import AIWorkspace

// The coordinator chat's tools (docs/COORDINATOR.md): read and change the plan, hand a step to an agent, watch and stop it,
// read what it did. Only for the project's coordinator chat, while its newest message is being answered, with the switch on.
// The rules are kept here, not in the prompt: each step runs in its own work tree and steps whose scopes overlap never run at
// once, a step failed twice is not handed out again, the goal changes only in a turn the user's message began, a step is done
// only once Git shows a commit with nothing outside its scope and `merge` took it into the main work tree.
public final class CoordinatorLink: ToolProvider {
    public static let shared = CoordinatorLink()
    var center: CoordinatorCenter { CoordinatorCenter.shared }
    public var active: Bool { CoordinatorCenter.enabled }
    public func tools() -> [[String: Any]] { [] }
    static let names: Set<String> = ["ledger_read", "plan_update", "dispatch", "agent_status", "agent_stop", "read_report", "step_diff", "merge", "ship"]
    static let diffLimit = 20_000

    private func main<T>(_ work: () throws -> T) rethrows -> T { Thread.isMainThread ? try work() : try DispatchQueue.main.sync(execute: work) }

    // The coordinator chat answering this very message, and its project.
    private func scope(_ context: ToolContext) -> CoordinatorRoom? {
        guard CoordinatorCenter.enabled, !CoordinatorCenter.openRooms, context.origin == .member, let turn = context.turn, let chats = center.chats else { return nil }
        guard let room = main({ chats.coordinator(room: context.room) }), room.openTurn == turn else { return nil }
        return room
    }

    // Why a coordinator chat's session gets no tools (its turn's record shows it); nil for every other chat.
    private func missing(_ context: ToolContext) -> String? {
        guard CoordinatorCenter.enabled, !CoordinatorCenter.openRooms, let chats = center.chats, let room = main({ chats.coordinator(room: context.room) }) else { return nil }
        if context.origin != .member { return "asked as \(context.origin.rawValue), not as the chat's member" }
        if context.turn == nil { return "the session names no turn (no account, or a screen-only session)" }
        return room.openTurn == nil ? "no answer is open in the chat" : "the session belongs to an earlier turn"
    }

    public func tools(context: ToolContext) -> [[String: Any]] {
        guard scope(context) != nil else {
            if let why = missing(context) { center.trace(room: context.room, "coordinator tools not listed: " + why) }
            return []
        }
        defer { center.trace(room: context.room, "coordinator tools listed: " + Self.names.sorted().joined(separator: ", ")) }
        let string: [String: Any] = ["type": "string"], strings: [String: Any] = ["type": "array", "items": string]
        let stepArg: [String: Any] = ["type": "object", "properties": ["step": string], "required": ["step"], "additionalProperties": false]
        return [
            ["name": "ledger_read", "description": "The whole ledger: work items with goals and done-when, every step with its state, scope, attempts, commit, report, recent decisions and events.",
             "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false]],
            ["name": "plan_update",
             "description": "Change one work item. Give item (W id) for existing work, or new_item {goal, done_when} for an independent request in a user turn. add: new steps {title, brief (what to do and how to check it, for an agent that never saw this chat), scope (paths, folders ending in /, globs), review (a reviewer of another company checks the agent), main (true: it works in the main work tree itself, alone, with the whole repository as its scope: to finish uncommitted work left there or for one small change)}. edit: {id, title?, brief?, scope?, review?} for planned or failed steps, or {id, state: \"planned\"} for a step in review (fix it: put what to fix in brief; it runs again in its own work tree). A step in review becomes done with merge (an older step without a work tree: state \"done\", which needs a commit and nothing outside its scope). drop: ids of planned or failed steps. To cancel a whole item in a user turn, give only item, drop_item: true and why (no running or review steps). goal, done_when: only when the user's message began this turn. why: required, one line for the record; given alone, it records a decision (why the message needs no work or cannot be done).",
             "inputSchema": ["type": "object", "properties": [
                "item": string, "new_item": ["type": "object", "properties": ["goal": string, "done_when": strings],
                                              "required": ["goal", "done_when"], "additionalProperties": false],
                "add": ["type": "array", "items": ["type": "object", "properties": ["title": string, "brief": string, "scope": strings, "review": ["type": "boolean"], "main": ["type": "boolean"]], "required": ["title", "brief"], "additionalProperties": false]],
                "edit": ["type": "array", "items": ["type": "object", "properties": ["id": string, "title": string, "brief": string, "scope": strings, "review": ["type": "boolean"], "state": ["type": "string", "enum": ["done", "planned"]]], "required": ["id"], "additionalProperties": false]],
                "drop_item": ["type": "boolean"], "drop": strings, "goal": string, "done_when": strings, "why": string], "required": ["why"], "additionalProperties": false]],
            ["name": "dispatch", "description": "Hand a planned (or once failed) step to an agent chat. It works in the step's own work tree (a branch from the main HEAD; a main step: the main work tree), commits and reports; you are woken when it ends. Steps whose scopes do not overlap run at the same time (as many as answering places allow, up to 9): dispatch each one. Refused while a running or in-review step's scope overlaps.",
             "inputSchema": stepArg],
            ["name": "agent_status", "description": "Each running step: its agent chat, how long it has run and whether it still answers. step: only that one.",
             "inputSchema": ["type": "object", "properties": ["step": string], "additionalProperties": false]],
            ["name": "agent_stop", "description": "Stop a running step's agent. The step stays running until its turn is seen to end, then goes back to planned (not counted as a failure).",
             "inputSchema": ["type": "object", "properties": ["step": string, "why": string], "required": ["step", "why"], "additionalProperties": false]],
            ["name": "read_report", "description": "A step's report from its agent and what Git shows after its base: commits, changed files, files outside its scope, uncommitted changes.",
             "inputSchema": stepArg],
            ["name": "step_diff", "description": "Read a step's changes from Git. step (its base to its commit) or range (sha, sha..sha, sha..HEAD, HEAD~n..HEAD); mode: diff (default), log, stat; paths: only these. Read only, cut at 20000 characters.",
             "inputSchema": ["type": "object", "properties": ["step": string, "range": string, "mode": ["type": "string", "enum": ["diff", "log", "stat"]], "paths": strings], "additionalProperties": false]],
            ["name": "merge", "description": "Take a step in review into the main work tree (after read_report and step_diff); a main step is already there: merge checks its commit is on main and nothing is left uncommitted, and marks it done. Refused when it changed files outside its scope or the main work tree has uncommitted changes; with conflicts against main nothing is merged (mark it planned: main goes into its work tree and the agent resolves them). Merged, the step is done. Merge steps one by one.",
             "inputSchema": stepArg],
            ["name": "ship", "description": "Ship one item (W id) when all its steps are done or dropped and its done-when is met. Ships run one at a time on shared HEAD: the app checks the work tree is clean, runs the project's full test command (test; not again when it already passed on exactly this SHA, as after a main step) and pushes exactly the SHA that passed. It runs in the background; you are woken with the result (a gate event). Agents never push.",
             "inputSchema": ["type": "object", "properties": ["item": string], "required": ["item"], "additionalProperties": false]],
        ]
    }

    public func call(_ name: String, _ arguments: [String: Any], context: ToolContext) -> [String: Any] {
        guard Self.names.contains(name) else { return ProjectTools.failure("Unknown tool: " + name) }
        let reply = perform(name, arguments, context: context)
        let text = ((reply["content"] as? [[String: Any]])?.first?["text"] as? String ?? "").replacingOccurrences(of: "\n", with: " ")
        center.trace(room: context.room, name + (reply["isError"] as? Bool == true ? " → refused: " + String(text.prefix(160)) : " → ok"))
        return reply
    }

    // Only a live ship allows concurrent work. An interrupted push or merge must still be reconciled.
    private func available(_ ledger: Ledger, for name: String, item: String, mainStep: Bool = false) -> Bool {
        guard ledger.pendingOperation != nil else { return true }
        guard name == "plan_update" || (name == "dispatch" && !mainStep),
              let shipping = ledger.items.first(where: { $0.state == .shipping }), shipping.id != item,
              CoordinatorShip.running(ledger.project) else { return false }
        return ledger.pendingOperation == "ship " + shipping.id || ledger.pendingOperation?.hasPrefix("push ") == true
    }

    private func perform(_ name: String, _ arguments: [String: Any], context: ToolContext) -> [String: Any] {
        guard let room = scope(context) else { return ProjectTools.failure("Coordinator tools work only in a project's coordinator chat while it answers, with the coordinator turned on.") }
        let store = center.store(project: room.project.groupKey)
        guard let ledger = store.load() else { return ProjectTools.failure("This project has no coordinator plan (\(store.url.path)).") }
        guard ledger.room == context.room else { return ProjectTools.failure("This plan belongs to another room.") }
        if ["dispatch", "merge", "plan_update", "ship"].contains(name),
           ledger.paused != nil || main({ center.saveFailures.contains(room.project.groupKey) }) ||
            !available(ledger, for: name, item: Self.text(arguments, "item")) {
            return ProjectTools.failure("Wait for the pending operation or check the saved plan.")
        }
        do {
            switch name {
            case "ledger_read": return Self.reply(String(decoding: try LedgerStore.encoder.encode(ledger), as: UTF8.self) + "\n\nFor a person: " + store.markdownURL.path)
            case "plan_update": return try planUpdate(arguments, room: room, coordinator: context.room, store: store, asker: context.asker)
            case "dispatch": return try dispatch(Self.text(arguments, "step"), room: room, coordinator: context.room, store: store)
            case "agent_status": return status(ledger, only: Self.text(arguments, "step"))
            case "agent_stop": return try stop(Self.text(arguments, "step"), why: Self.text(arguments, "why"), coordinator: context.room, store: store)
            case "read_report": return try report(Self.text(arguments, "step"), ledger: ledger, root: room.project.root)
            case "merge": return try merge(Self.text(arguments, "step"), room: room, coordinator: context.room, store: store, by: context.asker.map { $0.name } ?? "coordinator")
            case "ship": return try ship(Self.text(arguments, "item"), room: room, coordinator: context.room, store: store)
            default: return try diff(arguments, ledger: ledger, root: room.project.root)
            }
        } catch { return ProjectTools.failure(error.localizedDescription) }
    }

    static func reply(_ text: String) -> [String: Any] { ["content": [["type": "text", "text": text]], "isError": false] }
    static func text(_ arguments: [String: Any], _ key: String) -> String { (arguments[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    static func list(_ value: Any?) -> [String]? {
        (value as? [Any]).map { $0.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
    }

    private func planUpdate(_ arguments: [String: Any], room: CoordinatorRoom, coordinator: UUID, store: LedgerStore, asker: Account?) throws -> [String: Any] {
        let why = Self.text(arguments, "why")
        guard !why.isEmpty else { throw ProjectError.make("plan_update needs a why.") }
        let new = arguments["new_item"] as? [String: Any]
        let target = Self.text(arguments, "item")
        guard arguments["new_item"] == nil || (new != nil && arguments["item"] == nil && arguments["goal"] == nil && arguments["done_when"] == nil) else {
            throw ProjectError.make("Give new_item with its own goal and done_when, or item for existing work.")
        }
        let cancel = arguments["drop_item"] as? Bool == true
        if cancel && (!room.userStarted || target.isEmpty || !Set(arguments.keys).isSubset(of: ["item", "drop_item", "why"])) {
            throw ProjectError.make("Cancel work only in a user turn with item, drop_item: true and why.")
        }
        let fields = new ?? arguments
        let userGoal = fields["goal"] != nil || fields["done_when"] != nil || new != nil
        if userGoal && !room.userStarted {
            throw ProjectError.make("Only a user turn can create an item or change its goal or done-when.")
        }
        let goal = Self.text(fields, "goal"), doneWhen = Self.list(fields["done_when"])
        guard (new == nil || (!goal.isEmpty && doneWhen != nil)),
              (fields["goal"] == nil || !goal.isEmpty),
              (fields["done_when"] == nil || fields["done_when"] is [String]) else {
            throw ProjectError.make("Give a nonempty goal and a list of done_when conditions.")
        }
        let adds = (arguments["add"] as? [[String: Any]]) ?? [], edits = (arguments["edit"] as? [[String: Any]]) ?? []
        let drops = Self.list(arguments["drop"]) ?? []
        // A step marked done: Git must show a commit after its base and nothing outside its scope (checked before the save).
        let before = store.load()
        var checks: [String: AgentCheck] = [:]
        for edit in edits where Self.text(edit, "state") == "done" {
            let id = Self.text(edit, "id")
            guard let step = before?.step(id), step.item == target, step.state == .review, step.base != nil else { continue }
            guard !step.onMain else { throw ProjectError.make("\(id) worked in the main work tree: merge checks its commit and the clean tree and makes it done. Nothing was changed.") }
            guard step.tree == nil else { throw ProjectError.make("\(id) works in its own work tree: take it into main with merge (that makes it done). Nothing was changed.") }
            guard let check = try AgentCheck.of(step, root: room.project.root) else { continue }
            guard !check.commits.isEmpty else { throw ProjectError.make("\(id) cannot be done: Git shows no commit after its base. Nothing was changed.") }
            guard check.outside.isEmpty else { throw ProjectError.make("\(id) cannot be done: it changed files outside its scope (\(check.outside.prefix(10).joined(separator: ", "))). Mark it planned with what to fix, or widen the scope of a new step. Nothing was changed.") }
            checks[id] = check
        }
        let by = asker.map { $0.name } ?? "coordinator"
        var done: [String] = [], item = target
        try store.update { l in
            // Stop or a ship may have started during the Git checks above.
            guard l.room == coordinator, l.paused == nil, available(l, for: "plan_update", item: target) else { throw ProjectError.make("The plan was paused or an operation started. Nothing was changed.") }
            // Older CLI sessions set the first goal at the top level. Never infer an existing target.
            let firstGoal = arguments["item"] == nil && !goal.isEmpty && l.items.isEmpty
            if new != nil || firstGoal {
                item = l.addItem(goal: goal, doneWhen: doneWhen ?? [])
            } else if arguments["item"] == nil && !userGoal && adds.isEmpty && edits.isEmpty && drops.isEmpty {
                l.record(LedgerDecision(by: by, what: "note", why: why))
                return
            } else {
                guard let i = l.items.firstIndex(where: { $0.id == item && $0.state == .active }) else {
                    throw ProjectError.make("Give an active item id or new_item for a new request.")
                }
                if cancel {
                    for step in l.steps where step.item == item && step.state != .done && step.state != .dropped {
                        guard step.state == .planned || step.state == .failed else {
                            throw ProjectError.make("Resolve \(step.id) (\(step.state.rawValue)) before cancelling \(item).")
                        }
                        try l.move(step.id, to: .dropped)
                    }
                    done.append("cancel \(item)")
                    l.record(LedgerDecision(item: item, by: "user", what: "cancel", why: why))
                    l.archive(item: item, sha: nil)
                    return
                }
                if !goal.isEmpty { l.items[i].goal = goal }
                if let doneWhen { l.items[i].doneWhen = doneWhen }
            }
            if !goal.isEmpty { done.append("goal: " + goal) }
            if let doneWhen { done.append("done when: " + doneWhen.joined(separator: "; ")) }
            for add in adds {
                let title = Self.text(add, "title"), brief = Self.text(add, "brief")
                guard !title.isEmpty, !brief.isEmpty else { throw ProjectError.make("A new step needs a title and a brief. Nothing was changed.") }
                let main = add["main"] as? Bool ?? false
                guard main || add["scope"] != nil else { throw ProjectError.make("\(title): give a scope, or main: true for a step in the main work tree. Nothing was changed.") }
                let step = LedgerStep(id: l.nextStepID, item: item, title: String(title.prefix(200)), brief: brief, scope: Self.list(add["scope"]) ?? [], review: add["review"] as? Bool ?? false, main: main)
                l.steps.append(step); done.append("add \(step.id)" + (main ? " (main)" : ""))
            }
            for edit in edits {
                let id = Self.text(edit, "id")
                guard let i = l.steps.firstIndex(where: { $0.id == id && $0.item == item }) else { throw ProjectError.make("No step \(id) in \(item). Nothing was changed.") }
                let state = Self.text(edit, "state")
                if !state.isEmpty {
                    guard l.steps[i].state == .review else { throw ProjectError.make("\(id) is \(l.steps[i].state.rawValue): only a step in review is marked done or planned. Nothing was changed.") }
                    if state == "done" {
                        guard let check = checks[id] else { throw ProjectError.make("\(id) could not be checked. Nothing was changed.") }
                        if l.steps[i].commit == nil { l.steps[i].commit = check.commits.last }
                        try l.move(id, to: .done)
                    } else { try l.move(id, to: .planned) }
                    done.append("\(id) → \(state)")
                }
                let fields = ["title", "brief", "scope", "review"].filter { edit[$0] != nil }
                if !fields.isEmpty {
                    guard [.planned, .failed].contains(l.steps[i].state) else { throw ProjectError.make("\(id) is \(l.steps[i].state.rawValue): only planned or failed steps change. Nothing was changed.") }
                    if edit["title"] != nil { l.steps[i].title = String(Self.text(edit, "title").prefix(200)) }
                    if edit["brief"] != nil { l.steps[i].brief = Self.text(edit, "brief") }
                    if let scope = Self.list(edit["scope"]), !l.steps[i].onMain { l.steps[i].scope = scope }
                    if let review = edit["review"] as? Bool { l.steps[i].review = review }
                    done.append("edit \(id) (\(fields.joined(separator: ", ")))")
                }
            }
            for id in drops {
                guard l.step(id)?.item == item else { throw ProjectError.make("No step \(id) in \(item). Nothing was changed.") }
                try l.move(id, to: .dropped); done.append("drop \(id)")
            }
            l.record(LedgerDecision(item: item, by: userGoal ? "user" : by, what: done.isEmpty ? "note" : done.joined(separator: ", "), why: why))
        }
        center.noteActed(room: coordinator)
        return Self.reply(done.isEmpty ? "Recorded: " + why : "Plan changed: " + item + " · " + done.joined(separator: ", ") + ".")
    }

    // Why a step may not run now beside the others: as many running as allowed, or a running or in-review (not merged yet)
    // step whose scope overlaps (its files would conflict at the merge) somewhere other than the shared files. nil: it may.
    static func refusal(_ id: String, in ledger: Ledger, shared: Set<String> = []) -> String? {
        guard let step = ledger.step(id) else { return "No step \(id)." }
        let running = ledger.steps.filter { $0.state == .running }
        if running.count >= Ledger.mostRunning { return "\(running.count) steps run already (at most \(Ledger.mostRunning)): hand this out after one ends." }
        for other in ledger.steps where other.id != id && (other.state == .running || (other.state == .review && other.merged == nil)) {
            guard let (mine, theirs) = Scope.firstOverlap(step.scope, other.scope, shared: shared) else { continue }
            if step.onMain || other.onMain {
                let main = step.onMain ? id : other.id
                return "\(main) works in the main work tree and runs alone (\(other.id) \(other.state.rawValue)). Dispatch \(id) after \(other.id) is merged."
            }
            return "\(id)'s \(mine) \(how(mine, theirs)) \(other.id)'s \(theirs) (\(other.id) \(other.state.rawValue)): steps that may change the same files run one after another. "
                + "Dispatch \(id) after \(other.id) is merged, or give later steps file-level scopes."
        }
        return nil
    }
    static func how(_ mine: String, _ theirs: String) -> String {
        mine == theirs ? "is also in" : Scope.matches(mine, [theirs]) ? "is inside" : Scope.matches(theirs, [mine]) ? "contains" : "overlaps"
    }

    // request_scope (docs/COORDINATOR.md "Widening a scope mid-work"): a running step's agent asks for more paths and the app
    // decides at once, without the coordinator's AI, by the dispatch rule. Refused: a path that is broad or leaves the project
    // (`root`, the agent's work tree), one that overlaps a running or unmerged step's scope (the shared files exempt, as at
    // dispatch), or a widening past Ledger.mostScopeRequests. Allowed: the paths join the step's scope, which merge's strict
    // check reads, with an event the coordinator sees on its next turn and a decision. Returns the paths added and the scope.
    static func widen(_ l: inout Ledger, step id: String, run: UUID, paths asked: [String], why: String, root: String, shared: Set<String>) throws -> (added: [String], scope: [String]) {
        guard let i = l.steps.firstIndex(where: { $0.id == id }) else { throw ProjectError.make("No step \(id).") }
        let step = l.steps[i]
        guard !step.onMain else { throw ProjectError.make("\(id) works in the main work tree: its scope is already the whole repository.") }
        guard step.state == .running, step.run == run else { throw ProjectError.make("\(id) is not running in this turn.") }
        guard !why.isEmpty else { throw ProjectError.make("request_scope needs a why.") }
        var added: [String] = []
        for raw in asked {
            var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while path.hasPrefix("./") { path.removeFirst(2) }
            if let bad = Self.badScopePath(path, root: root) { throw ProjectError.make("\(raw.isEmpty ? "''" : raw) \(bad).") }
            if !added.contains(path) && !step.scope.contains(path) && !Scope.matches(path, step.scope) { added.append(path) }
        }
        guard !added.isEmpty else { return ([], step.scope) }
        let used = step.scopeRequests ?? 0
        guard used < Ledger.mostScopeRequests else { throw ProjectError.make("\(id) has widened its scope \(used) times already (at most \(Ledger.mostScopeRequests)).") }
        for other in l.steps where other.id != id && (other.state == .running || (other.state == .review && other.merged == nil)) {
            guard let (mine, theirs) = Scope.firstOverlap(added, other.scope, shared: shared) else { continue }
            throw ProjectError.make("\(mine) \(how(mine, theirs)) \(other.id)'s \(theirs) (\(other.item) \(other.id) \(other.state.rawValue)): two steps may not change the same files at once.")
        }
        l.steps[i].scope += added; l.steps[i].scopeRequests = used + 1
        let text = "\(id) scope widened: \(added.joined(separator: ", ")) — \(why.prefix(300))"
        l.events.append(LedgerEvent(kind: .dispatch, step: id, run: run, text: text))   // the terms of its handout changed
        l.record(LedgerDecision(item: step.item, by: "app", what: "widen \(id) scope: " + added.joined(separator: ", "), why: "its agent asked: " + String(why.prefix(300))))
        return (added, l.steps[i].scope)
    }
    // Why a path cannot join a scope (nil: it may): everything or most of the project, Git's own files, or outside the project.
    static func badScopePath(_ path: String, root: String) -> String? {
        let parts = path.split(separator: "/")
        if ["", ".", "/", "*", "**"].contains(path) || path.contains("**") || path.first.map({ "*?[".contains($0) }) == true {
            return "is too broad: name the files you need"
        }
        if path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return "has a control character" }
        // A glob such as ".*" reaches .git too ("*" crosses "/").
        if path.hasPrefix(".git") || parts.contains(".git") || Scope.overlaps(path, ".git/") { return "is Git's own: never in a scope" }
        let top = URL(fileURLWithPath: root).resolvingSymlinksInPath().standardizedFileURL.path
        let resolved = URL(fileURLWithPath: top).appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL.path
        if path.hasPrefix("/") || path.hasPrefix("~") || parts.contains("..") || !resolved.hasPrefix(top + "/") { return "is outside the project" }
        return nil
    }
    // GitLink's request_scope for the agent of `step` doing `run`: decided and saved now. `tree`: its work tree; `main`: the
    // main work tree, whose shared list counts (as at dispatch).
    static func requestScope(_ arguments: [String: Any], step id: String, run: UUID, project: String, tree: String, main: String) throws -> String {
        let paths = (arguments["paths"] as? [Any])?.compactMap { $0 as? String } ?? []
        guard !paths.isEmpty, paths.count <= 20 else { throw ProjectError.make("Give paths: 1 to 20 repo-relative files you need, and why.") }
        let why = text(arguments, "why"), shared = Scope.shared(root: main).files
        var refused: String?, result: (added: [String], scope: [String]) = ([], [])
        let store = CoordinatorCenter.shared.store(project: project)
        guard store.load() != nil else { throw ProjectError.make("This project has no coordinator plan.") }
        do {
            try store.update { l in
                do { result = try widen(&l, step: id, run: run, paths: paths, why: why, root: tree, shared: shared) }
                catch { refused = error.localizedDescription; throw error }
            }
        } catch {
            throw ProjectError.make("Refused: " + (refused ?? error.localizedDescription) + " Do not change those files; write what must change there under outside: in your report instead.")
        }
        if result.added.isEmpty { return "Already in your scope; nothing changed. Scope: " + result.scope.joined(separator: ", ") }
        return "Allowed: \(result.added.joined(separator: ", ")) joined \(id)'s scope (merge accepts them). Scope now: " + result.scope.joined(separator: ", ")
    }

    // The step's own work tree: the one it already has (main merged into it first when its last merge found conflicts, the
    // markers left for the agent; a merge of main still half done there is left as it is for the agent to finish), else a
    // new one from the main HEAD, under the main work tree's lock (another chat writing the project makes it wait). Several
    // tries of a step that lost its tree take the next of 9 numbers.
    static func workTree(_ step: LedgerStep, ledger: Ledger, project: ProjectBinding) throws -> (tree: SubWork.Tree, conflicts: [String]) {
        if let tree = step.tree, FileManager.default.fileExists(atPath: tree.path) {
            _ = try checkedTree(tree, project: project)
            if (try? ProjectProcess.git(["rev-parse", "-q", "--verify", "MERGE_HEAD"], root: tree.path)) != nil {
                let left = try ProjectProcess.git(["diff", "--name-only", "--diff-filter=U"], root: tree.path).split(whereSeparator: \.isNewline).map(String.init)
                return (tree, left.isEmpty ? step.conflicts ?? [] : left)
            }
            guard let old = step.conflicts, !old.isEmpty else { return (tree, []) }
            return (tree, try SubWork.resync(project, tree))
        }
        let split = "co-" + ledger.room.uuidString.prefix(8).lowercased() + "-" + step.id.lowercased()
        guard let n = try (1...9).first(where: { n in
            let left = try SubWork.leftover(project, split: split, n: n)
            return !left.exists && !left.branch && left.listed == nil
        }) else { throw ProjectError.make("\(step.id) has used all 9 of its work trees; add a new step instead.") }
        return (try CoordinatorShip.createTree(project, split: split, n: n), [])
    }

    private static func checkedTree(_ tree: SubWork.Tree, project: ProjectBinding) throws -> ProjectBinding {
        let working = try ProjectProcess.inspect(tree.path)
        guard working.common == project.common, working.root != project.root, tree.branch.hasPrefix("sub/"),
              try ProjectProcess.git(["branch", "--show-current"], root: working.root) == tree.branch else {
            throw ProjectError.make("The step's checkout no longer matches its project and branch.")
        }
        return working
    }

    private func scopeForDispatch(_ id: UUID, _ original: CoordinatorRoom) -> Bool {
        CoordinatorCenter.enabled && !CoordinatorCenter.openRooms && center.chats?.coordinator(room: id) == original
    }

    private func dispatch(_ id: String, room: CoordinatorRoom, coordinator: UUID, store: LedgerStore) throws -> [String: Any] {
        guard let chats = center.chats else { throw ProjectError.make("The chats are not ready.") }
        guard let ledger = store.load(), let step = ledger.step(id) else { throw ProjectError.make("No step \(id).") }
        guard available(ledger, for: "dispatch", item: step.item, mainStep: step.onMain) else {
            throw ProjectError.make("Wait for the pending operation before dispatching this step.")
        }
        guard ledger.paused == nil else { throw ProjectError.make("The coordinator is paused (\(ledger.paused ?? "")); the user's next message lets it go on.") }
        guard [.planned, .failed].contains(step.state) else { throw ProjectError.make("\(id) is \(step.state.rawValue): only a planned or failed step is handed out.") }
        guard step.attempts < Ledger.mostAttempts else { throw ProjectError.make("\(id) failed \(step.attempts) times and is not handed out again. Change the plan: a different step, or drop it.") }
        // Read now from the main work tree, so an edit of the list counts from the next dispatch.
        let shared = Scope.shared(root: room.project.root)
        let ignored = shared.ignored.isEmpty ? "" : " Note: \(Scope.sharedList) ignores \(shared.ignored.joined(separator: ", ")) (only exact files are shared)."
        if let why = Self.refusal(id, in: ledger, shared: shared.files) { throw ProjectError.make(why + ignored) }
        let slots = "No answering place is free for an agent now (two stay for the user's chats). You are woken when a running agent ends; hand it out then."
        guard main({ chats.freeAgentSlots }) > 0 else { throw ProjectError.make(slots) }
        let mainHead = try ProjectProcess.git(["rev-parse", "HEAD"], root: room.project.root)
        // A main step works in the main work tree from its HEAD (what is left uncommitted there is part of its work). Handed
        // out again (usage limit, a stop, a fix), it keeps its first base while that is still under HEAD, so commits an earlier
        // try made still count as its work.
        let kept = step.onMain ? step.base.flatMap { old in (try? ProjectProcess.git(["merge-base", "--is-ancestor", old, mainHead], root: room.project.root)) != nil ? old : nil } : nil
        var tree: SubWork.Tree?, conflicts: [String] = [], working: ProjectBinding?, base = kept ?? mainHead
        if !step.onMain {
            let made = try Self.workTree(step, ledger: ledger, project: room.project)
            tree = made.tree; conflicts = made.conflicts
            // Kept at once, so a start that fails below leaves no work tree the plan does not know (the next try reuses it).
            if step.tree != made.tree { try store.update { l in if let i = l.steps.firstIndex(where: { $0.id == id }) { l.steps[i].tree = made.tree } } }
            // Where its work starts: where its branch meets the main HEAD; with main's merge still open in it, the main it takes in.
            let open = try? ProjectProcess.git(["rev-parse", "-q", "--verify", "MERGE_HEAD"], root: made.tree.path)
            base = try ProjectProcess.git(["merge-base", mainHead, open ?? "HEAD"], root: made.tree.path)
            working = try Self.checkedTree(made.tree, project: room.project)
        }
        // On the main thread from the save to the start, so the agent's end (main thread too) never comes before the step runs.
        let refused: String? = try main {
            guard scopeForDispatch(coordinator, room) else { return "The coordinator stopped or changed." }
            guard chats.freeAgentSlots > 0 else { return slots }
            let agent = step.room.flatMap { chats.exists(room: $0) ? $0 : nil }
                ?? chats.agentRoom(project: room.project, title: "\(id) \(step.title)", coordinator: coordinator, step: id, lock: room.lock)
            let attached = working.map { chats.attach(room: agent, tree: $0, project: room.project) } ?? chats.attachMain(room: agent, project: room.project)
            guard attached else { return "The agent chat or the step's work tree is gone." }
            let run = UUID()
            let saved = try store.update { l in
                guard l.paused == nil, l.room == coordinator, available(l, for: "dispatch", item: step.item, mainStep: step.onMain) else { throw ProjectError.make("Plan changed.") }
                // Again inside the save: two dispatches at once never both pass.
                if let why = Self.refusal(id, in: l, shared: shared.files) { throw ProjectError.make(why + ignored) }
                guard (l.step(id)?.attempts ?? 0) < Ledger.mostAttempts else { throw ProjectError.make("\(id) failed \(Ledger.mostAttempts) times and is not handed out again.") }
                if l.step(id)?.state == .failed { try l.move(id, to: .planned) }
                try l.move(id, to: .running)
                guard let i = l.steps.firstIndex(where: { $0.id == id }) else { return }
                l.steps[i].run = run; l.steps[i].room = agent; l.steps[i].base = base; l.steps[i].dispatchedAt = Date(); l.steps[i].commit = nil
                l.steps[i].tree = tree; l.steps[i].conflicts = conflicts.isEmpty ? nil : conflicts; l.steps[i].merged = nil
                l.events.append(LedgerEvent(kind: .dispatch, step: id, run: run, text: "handed to its agent chat in \(tree?.branch ?? "the main work tree") at \(base.prefix(9))"
                                            + (conflicts.isEmpty ? "" : "; main went into its work tree with conflicts left in " + conflicts.joined(separator: ", ")), seen: true))
            }
            guard let current = saved.step(id) else { return "No step \(id)." }
            if let why = chats.dispatch(room: agent, run: run, brief: CoordinatorBrief.agent(current, ledger: saved), review: current.review) {
                _ = try? store.update { l in
                    try l.move(id, to: .planned)
                    l.events.append(LedgerEvent(kind: .dispatch, step: id, run: run, text: "not started: " + why, seen: true))
                }
                return why
            }
            return nil
        }
        if let refused { throw ProjectError.make(refused) }
        center.noteActed(room: coordinator)
        if tree == nil { return Self.reply("\(id) handed to its agent in the main work tree (it runs alone). You are woken when it ends; end this answer." + ignored) }
        return Self.reply("\(id) handed to its agent (work tree \(tree?.branch ?? "")). You are woken when it ends. Hand out other steps whose scopes do not overlap now, or end this answer." + ignored)
    }

    // A step in review into the main work tree: strict (nothing outside its scope), conflicts checked against main as it is
    // now, under the main work tree's lock. Merged: done. Conflicts: recorded, nothing merged; planned again, main goes into
    // its work tree for the agent to resolve.
    private func merge(_ id: String, room: CoordinatorRoom, coordinator: UUID, store: LedgerStore, by: String) throws -> [String: Any] {
        guard let step = store.load()?.step(id) else { throw ProjectError.make("No step \(id).") }
        guard step.state == .review else { throw ProjectError.make("\(id) is \(step.state.rawValue): only a step in review is merged.") }
        if step.onMain { return try finishMain(step, room: room, coordinator: coordinator, store: store, by: by) }
        guard let tree = step.tree else { throw ProjectError.make("\(id) has no work tree of its own (it worked on main): mark it done with plan_update.") }
        guard let sha = step.commit else { throw ProjectError.make("\(id) has no commit to merge.") }
        let main = WorkspaceBinding(roots: [WorkspaceRoot(path: room.project.root, directory: true, writable: true)], level: .execute, project: room.project)
        let held = try ProjectWork.acquire(main)
        defer { ProjectWork.release(held) }
        guard self.main({ scopeForDispatch(coordinator, room) }) else { throw ProjectError.make("Coordinator changed.") }
        let before = try ProjectProcess.git(["rev-parse", "HEAD"], root: room.project.root)
        try store.update { l in
            guard l.paused == nil, l.pendingOperation == nil, l.step(id) == step else { throw ProjectError.make("Step changed during merge.") }
            l.pendingOperation = "merge " + id + " " + sha
        }
        let result: SubWork.Merge
        do { result = try SubWork.merge(room.project, tree, sha: sha, owned: step.scope, reported: true, strict: true) }
        catch {
            if !SubWork.halfMerged(room.project),
               (try? ProjectProcess.git(["rev-parse", "HEAD"], root: room.project.root)) == before,
               (try? ProjectProcess.git(["status", "--porcelain"], root: room.project.root)) == "" {
                try store.update { $0.pendingOperation = nil }
            }
            throw error
        }
        guard let merged = result.merged else {
            try store.update { l in
                guard let i = l.steps.firstIndex(where: { $0.id == id }) else { return }
                l.pendingOperation = nil
                l.steps[i].conflicts = result.conflicts
                l.events.append(LedgerEvent(kind: .gate, step: id, text: "not merged: conflicts with main \(result.head.prefix(9)) in " + result.conflicts.joined(separator: ", "), seen: true))
            }
            center.noteActed(room: coordinator)
            return Self.reply("Not merged: \(id) conflicts with main (\(result.head.prefix(9))) in " + result.conflicts.joined(separator: ", ")
                              + ". Mark it planned with plan_update (main goes into its work tree and the agent resolves the conflicts), or drop it.")
        }
        try store.update { l in
            try l.move(id, to: .done)
            guard let i = l.steps.firstIndex(where: { $0.id == id }) else { return }
            l.pendingOperation = nil
            l.steps[i].merged = merged; l.steps[i].conflicts = nil
            l.record(LedgerDecision(item: step.item, by: by, what: "merge \(id) → \(merged.prefix(9))", why: "reviewed; inside its scope"))
            l.events.append(LedgerEvent(kind: .gate, step: id, text: "merged into main: \(merged.prefix(9))", seen: true))
        }
        center.noteActed(room: coordinator)
        return Self.reply("Merged \(id) (\(sha.prefix(9))): main is now \(merged.prefix(9)). \(id) is done.")
    }

    // A main step's commit is already on main: done once Git shows it there and nothing is left uncommitted.
    private func finishMain(_ step: LedgerStep, room: CoordinatorRoom, coordinator: UUID, store: LedgerStore, by: String) throws -> [String: Any] {
        let id = step.id, root = room.project.root
        guard let sha = step.commit else { throw ProjectError.make("\(id) has no commit.") }
        guard (try? ProjectProcess.git(["merge-base", "--is-ancestor", sha, "HEAD"], root: root)) != nil else {
            throw ProjectError.make("\(id)'s commit \(sha.prefix(9)) is not on the checked-out branch. Mark it planned with what to fix.")
        }
        guard try ProjectProcess.git(["status", "--porcelain"], root: root).isEmpty else {
            throw ProjectError.make("\(id) left uncommitted changes in the main work tree. Mark it planned with what to commit, or drop them in a new main step.")
        }
        try store.update { l in
            guard l.paused == nil, l.pendingOperation == nil, l.step(id) == step else { throw ProjectError.make("Step changed.") }
            try l.move(id, to: .done)
            guard let i = l.steps.firstIndex(where: { $0.id == id }) else { return }
            l.steps[i].merged = sha
            l.record(LedgerDecision(item: step.item, by: by, what: "\(id) done on main at \(sha.prefix(9))", why: "reviewed; committed on main, nothing left uncommitted"))
            l.events.append(LedgerEvent(kind: .gate, step: id, text: "done on main: \(sha.prefix(9))", seen: true))
        }
        center.noteActed(room: coordinator)
        return Self.reply("\(id) is done: its commit \(sha.prefix(9)) is on main and the work tree is clean.")
    }

    // The checks that need no lock or test are made now, so a plain mistake comes back at once; the gate makes them again.
    private func ship(_ item: String, room: CoordinatorRoom, coordinator: UUID, store: LedgerStore) throws -> [String: Any] {
        try CoordinatorShip.start(item: item, room: room, coordinator: coordinator, store: store)
        center.noteActed(room: coordinator)
        return Self.reply("Ship started for \(item): the full test runs, then the tested SHA is pushed if it passed. End this answer; you are woken with the result.")
    }

    private func status(_ ledger: Ledger, only: String) -> [String: Any] {
        let steps = ledger.steps.filter { only.isEmpty ? $0.state == .running : $0.id == only }
        guard !steps.isEmpty else { return Self.reply(only.isEmpty ? "No step is running." : "No step \(only).") }
        let chats = center.chats
        return Self.reply(steps.map { s in
            let answering = s.room.map { room in main { chats?.isAnswering(room: room) == true } } ?? false
            let minutes = s.dispatchedAt.map { Int(Date().timeIntervalSince($0) / 60) }
            return "\(s.item) \(s.id) \(s.state.rawValue)\(s.stopping ? " (stopping)" : "") · agent chat \(s.room?.uuidString ?? "none") · "
                + (answering ? "answering" : "not answering") + (minutes.map { " · \($0) min since handed out" } ?? "")
        }.joined(separator: "\n"))
    }

    private func stop(_ id: String, why: String, coordinator: UUID, store: LedgerStore) throws -> [String: Any] {
        guard !why.isEmpty else { throw ProjectError.make("agent_stop needs a why.") }
        guard let step = store.load()?.step(id), step.state == .running, let agent = step.room else { throw ProjectError.make("\(id) is not running.") }
        try store.update { l in
            guard let i = l.steps.firstIndex(where: { $0.id == id }) else { return }
            l.steps[i].stopping = true
            l.events.append(LedgerEvent(kind: .stop, step: id, run: step.run, text: "stop asked: " + why, seen: true))
        }
        main { center.chats?.stop(room: agent) }
        center.noteActed(room: coordinator)
        return Self.reply("Stopping \(id). It goes back to planned once its turn has ended.")
    }

    private func report(_ id: String, ledger: Ledger, root: String) throws -> [String: Any] {
        guard let step = ledger.step(id) else { throw ProjectError.make("No step \(id).") }
        var lines: [String] = []
        if let base = step.base, let check = try AgentCheck.of(step, root: root) {
            if !check.outside.isEmpty { lines.append("WARNING: files changed outside the scope: " + check.outside.joined(separator: ", ")) }
            if check.dirty { lines.append("WARNING: uncommitted changes are left in the project.") }
            if let tree = step.tree { lines.append("Work tree: \(tree.path) (branch \(tree.branch))" + (step.merged.map { "; merged into main at \($0.prefix(9))" } ?? "")) }
            if let conflicts = step.conflicts { lines.append("Its last merge conflicted with main in: " + conflicts.joined(separator: ", ")) }
            lines.append("Git after base \(base.prefix(9)): \(check.commits.count) commit(s) \(check.commits.map { String($0.prefix(9)) }.joined(separator: " ")); changed: \(check.changed.joined(separator: ", "))")
        } else { lines.append("Not handed out yet.") }
        lines.append("State: \(step.state.rawValue), attempts \(step.attempts)" + (step.lastFailure.map { ", last failure: " + $0 } ?? ""))
        if let r = step.report {
            lines.append("Report: status \(r.status.rawValue), commit \(r.commit ?? "none"), changed \(r.changed.joined(separator: ", "))")
            lines.append("Tests: " + (r.tests.isEmpty ? "none" : r.tests.map { $0.command + ($0.passed.map { $0 ? " pass" : " fail" } ?? "") }.joined(separator: ", ")))
            if let unsure = r.unsure { lines.append("Unsure: " + unsure) }
            if let outside = r.outside { lines.append("Outside: " + outside) }
            lines.append("Answer's end:\n" + String(r.raw.suffix(3000)))
        }
        return Self.reply(lines.joined(separator: "\n"))
    }

    // Fixed argument lists only: a revision is a hex sha or HEAD (with ~n or ^), alone or as a..b; a path never starts with
    // "-" or climbs out.
    static func validRange(_ range: String) -> Bool {
        let rev = "([0-9a-fA-F]{4,40}|HEAD)(~[0-9]{1,3}|\\^{1,3})?"
        return range.range(of: "^\(rev)(\\.\\.\(rev))?$", options: .regularExpression) != nil
    }
    private func diff(_ arguments: [String: Any], ledger: Ledger, root: String) throws -> [String: Any] {
        var range = Self.text(arguments, "range"), root = root
        let id = Self.text(arguments, "step")
        if !id.isEmpty {
            guard let step = ledger.step(id), let base = step.base else { throw ProjectError.make("\(id) has no base yet (never handed out).") }
            range = base + ".." + (step.commit ?? "HEAD")
            // HEAD of a step still working is its own work tree's.
            if step.commit == nil, let tree = step.tree, FileManager.default.fileExists(atPath: tree.path) { root = tree.path }
        }
        guard Self.validRange(range) else { throw ProjectError.make("Give a step or a range: sha, sha..sha, sha..HEAD or HEAD~n..HEAD.") }
        let paths = Self.list(arguments["paths"]) ?? []
        guard paths.allSatisfy({ !$0.hasPrefix("-") && !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") }) else { throw ProjectError.make("Paths are relative to the project, inside it.") }
        let args: [String]
        switch Self.text(arguments, "mode") {
        case "log": args = ["log", "--oneline", "--no-color", range.contains("..") ? range : range + "^!"]
        case "stat": args = range.contains("..") ? ["diff", "--stat", "--no-color", "--no-ext-diff", range] : ["show", "--stat", "--no-color", "--format=%h %s", range]
        default: args = ["diff", "--no-color", "--no-ext-diff", range.contains("..") ? range : range + "^!"]
        }
        let out = try ProjectProcess.git(args + (paths.isEmpty ? [] : ["--"] + paths), root: root)
        let cut = out.count > Self.diffLimit ? String(out.prefix(Self.diffLimit)) + "\n… (cut at \(Self.diffLimit) characters; give paths to see the rest)" : out
        return Self.reply(cut.isEmpty ? "(no changes)" : cut)
    }
}
