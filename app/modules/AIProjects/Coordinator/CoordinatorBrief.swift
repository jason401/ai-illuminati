import Foundation

// What the coordinator's agents and the coordinator itself are told (docs/COORDINATOR.md). Both are made again for every
// turn from the ledger (the coordinator keeps no memory of its own between turns), in fixed forms.
public enum CoordinatorBrief {
    // A turn the app started (an agent ended, a gate result, a retry): not the user's message, so it may not change the goal.
    public static let wakeMark = "[Coordinator woken by the app]"
    public static func isWake(_ question: String) -> Bool { question.hasPrefix(wakeMark) }

    public static func eventLabel(_ event: LedgerEvent, ledger: Ledger) -> String {
        guard let id = event.step else { return event.kind.rawValue }
        let item = ledger.step(id)?.item ?? ledger.history.last { $0.steps.contains { $0.id == id } }?.id
        return event.kind.rawValue + " " + (item.map { $0 + " " } ?? "") + id
    }

    // The coordinator turn's extra: its role, the goal, the steps, recent decisions, the events it has not seen and the rules.
    // `main`: the main work tree's state now (clean, or its uncommitted files), so unfinished work there is seen.
    public static func prompt(_ ledger: Ledger, ledgerFile: String, main: String? = nil) -> String {
        func line(_ text: String, _ most: Int) -> String { String(text.replacingOccurrences(of: "\n", with: " ").prefix(most)) }
        var lines = ["[Project coordinator]",
                     "You are this project's coordinator. You plan, hand steps to agent chats, check what they did, merge it and change the plan "
                     + "from it. You never change the project yourself: this turn reads the project only, and agents do every change. Your tools "
                     + "(the app's, named mcp__illuminati__<name> in some CLIs): ledger_read, plan_update, dispatch, agent_status, agent_stop, "
                     + "read_report, step_diff, merge, ship.",
                     "", "Active work items:"]
        if ledger.items.isEmpty { lines.append("(none)") }
        if let paused = ledger.paused { lines.append("Paused: " + paused) }
        if let main { lines.append("Main work tree: " + main) }
        for item in ledger.items {
            lines += ["", "\(item.id) (\(item.state.rawValue)) Goal: " + line(item.goal, 600)]
            for (n, done) in item.doneWhen.enumerated() { lines.append("Done when \(n + 1): " + line(done, 300)) }
            lines.append("Steps (id | state | title | scope | attempts | commit | last failure):")
            for s in ledger.steps where s.item == item.id {
                lines.append("\(s.id) | \(s.state.rawValue)\(s.stopping ? " (stopping)" : "") | \(line(s.title, 120)) | \(s.scope.joined(separator: ", ")) | \(s.attempts) | \(s.commit.map { String($0.prefix(9)) } ?? "-") | \(line(s.lastFailure ?? "-", 300))")
            }
        }
        let decisions = ledger.decisions.suffix(10)
        if !decisions.isEmpty {
            lines += ["", "Recent decisions (oldest first):"]
            for d in decisions { lines.append("- [\(d.item ?? "-")] (\(d.by)) \(line(d.what, 200)) — \(line(d.why, 200))") }
        }
        let unseen = ledger.events.filter { !$0.seen }
        lines += ["", "New events since your last turn:"] + (unseen.isEmpty ? ["(none)"] : unseen.map { "- \(eventLabel($0, ledger: ledger)): \(line($0.text, 600))" })
        lines += ["", "Rules:",
                  "- Answer questions and discussion directly. No plan_update is needed for conversation. When the user asks for work, "
                  + "use plan_update with new_item {goal, done_when} and add for each independent request. For follow-up work on an existing item, "
                  + "give item (e.g. W2) with add, edit or drop. Never replace another request. Dispatch by globally unique step id.",
                  "- If the user cancels a request, resolve running or review steps, then use plan_update with item, drop_item: true and why to archive without a push.",
                  "- Never give the user commands to run or ask the user to commit, test or push: agents change, commit and test, and ship pushes.",
                  "- Keep each step small, with a narrow scope (paths, folders ending in /, globs). Steps whose scopes do not overlap run "
                  + "at the same time, each in its own work tree from the main HEAD: dispatch each of them. Overlapping ones, even across items, are refused until the other is merged. "
                  + "Steps whose scopes overlap only on files listed in tools/coordinator_shared.txt run at the same time too: you need not order them by hand.",
                  "- An agent may widen its own step's scope mid-work (request_scope): the app allows it at once only when no running or in-review "
                  + "step's scope overlaps the new paths, at most 3 times per step. A 'scope widened' event says so, and the step's scope above is already the widened one.",
                  "- Never give a shared folder such as tools/tests/ or docs/ as a scope: list only the files the step will touch. When a step "
                  + "creates a new file, name it in the scope and the brief (e.g. tools/tests/title_center.swift).",
                  "- A main step (add {main: true}) works in the main work tree itself and runs alone: use it to finish uncommitted work "
                  + "left there (a work tree from HEAD cannot see it, and merge and ship refuse a main work tree with uncommitted changes) "
                  + "and for a small change that needs one step. Its agent commits on main and runs the full test; merge then marks it done.",
                  "- Whenever a place may be free (an agent just ended), dispatch every planned step that can run now in this turn; do not leave it for later.",
                  "- A step that failed twice cannot be handed out again: change the plan (a new, different step) instead.",
                  "- A step in review: read_report (and step_diff), then merge it (that makes it done), or plan_update edit {id, state: planned} "
                  + "with what to fix. Merge refuses files outside the scope; with conflicts, mark it planned and dispatch it again.",
                  "- plan_update needs a why. Create items or change their goal and done-when only in a turn the user's message began.",
                  "- Do not ask the user what you can decide. When an item's done-when is met and all its steps are done or dropped, "
                  + "call ship with its item id. This tests and pushes shared HEAD, including other merged work. Only that item moves to history. "
                  + "Ship one at a time. On the result wake, report it and continue other work, including the next ready ship.",
                  "The whole plan: " + ledgerFile]
        return lines.joined(separator: "\n")
    }

    // The agent's message: one step, its scope and the goal it serves (the rules come with agentNote).
    public static func agent(_ step: LedgerStep, ledger: Ledger) -> String {
        let goal = ledger.items.first { $0.id == step.item }?.goal ?? ""
        var text = "Goal of \(step.item): \(goal)\nStep \(step.id): \(step.title)\n\(step.brief)\n\nScope (change only these): "
            + (step.onMain ? "the whole repository" : step.scope.isEmpty ? "(none given: change nothing, report what you would change under outside)" : step.scope.joined(separator: ", "))
        if let failure = step.lastFailure, step.attempts > 0 { text += "\nThe last try failed: \(failure.prefix(600))" }
        if let tree = step.tree {
            text += "\nYou work in this step's own work tree (\(tree.path), branch \(tree.branch)); commit there. The main work tree is read only."
            if let note = tree.setupNote { text += "\n" + note }
        }
        if step.onMain {
            text += "\nYou work in the project's main work tree. Uncommitted changes there may be someone's unfinished work: read them "
                + "(git status, git diff, git diff --cached), finish them as this step says and commit them. When everything is committed and the "
                + "tree is clean, run the full test (project_run test) on that commit: the coordinator then pushes it without testing it again. "
                + "Leave nothing uncommitted; a file that must not be committed goes under \"unsure\"."
        }
        if let conflicts = step.conflicts, !conflicts.isEmpty {
            text += "\nMain was merged into your work tree and conflicts with your earlier work: resolve the conflict markers in "
                + conflicts.joined(separator: ", ") + ", keep both sides' intent, then git_commit (it finishes the merge)."
        }
        return text
    }

    // Added to every agent turn (the turn's extra): one step, commit only, the report block at the end.
    public static let agentNote = """
    [Coordinator's agent]
    A project coordinator handed you one step of its plan. Do only this step and stay inside its scope. When you find you need
    a file outside it, call request_scope {paths, why} first: the app widens the scope at once when no other running step may
    change those files. What it refuses, and anything else that must change outside the scope, goes under "outside" instead
    of changing it. Commit with git_commit when it works; do not push (there is no
    push tool: the coordinator pushes after the full test). Run test-quick and the tests for what you changed, not the full test
    (unless your step works in the main work tree: then the full test after your commit, as its text says).
    Do not ask the user; write what you are unsure of under "unsure". End your answer with this block, filled in:
    [report]
    status: done | blocked | failed
    commit: <sha or none>
    changed: <paths, comma separated>
    tests: <command> pass|fail, …
    unsure: <or none>
    outside: <or none>
    [/report]
    """
}
