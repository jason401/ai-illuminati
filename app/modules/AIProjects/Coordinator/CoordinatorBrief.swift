import Foundation

// What the coordinator's agents and the coordinator itself are told (docs/COORDINATOR.md). Both are made again for every
// turn from the ledger (the coordinator keeps no memory of its own between turns), in fixed forms.
public enum CoordinatorBrief {
    // A turn the app started (an agent ended, a gate result, a retry): not the user's message, so it may not change the goal.
    public static let wakeMark = "[Coordinator woken by the app]"
    public static func isWake(_ question: String) -> Bool { question.hasPrefix(wakeMark) }
    // The app's one reminder after the user's message got an answer that changed nothing in the plan: a wake that still
    // speaks for that message, so it may set the goal (CoordinatorRoom.userStarted).
    public static let nudgeMark = wakeMark + " Reminder"
    public static func isNudge(_ question: String) -> Bool { question.hasPrefix(nudgeMark) }
    public static func nudge(_ message: String) -> String {
        nudgeMark + ": your answer to the user's message changed nothing in the plan. The user's message was: \""
            + String(message.prefix(600)) + "\". Act on it now: plan_update (goal, done_when, steps) and dispatch; uncommitted work in the "
            + "main work tree is finished by a main step. If it needs no work or cannot be done, record why with plan_update {why} alone."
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
                     "", "Goal: " + (ledger.goal.isEmpty ? "(none yet: ask the user, or set it with plan_update when the user's message gives it)" : line(ledger.goal, 600))]
        for (n, done) in ledger.doneWhen.enumerated() { lines.append("Done when \(n + 1): " + line(done, 300)) }
        if let paused = ledger.paused { lines.append("Paused: " + paused) }
        if let main { lines.append("Main work tree: " + main) }
        lines += ["", "Steps (id | state | title | scope | attempts | commit | last failure):"]
        if ledger.steps.isEmpty { lines.append("(none)") }
        for s in ledger.steps {
            lines.append("\(s.id) | \(s.state.rawValue)\(s.stopping ? " (stopping)" : "") | \(line(s.title, 120)) | \(s.scope.joined(separator: ", ")) | \(s.attempts) | \(s.commit.map { String($0.prefix(9)) } ?? "-") | \(line(s.lastFailure ?? "-", 300))")
        }
        let decisions = ledger.decisions.suffix(10)
        if !decisions.isEmpty {
            lines += ["", "Recent decisions (oldest first):"]
            for d in decisions { lines.append("- (\(d.by)) \(line(d.what, 200)) — \(line(d.why, 200))") }
        }
        let unseen = ledger.events.filter { !$0.seen }
        lines += ["", "New events since your last turn:"] + (unseen.isEmpty ? ["(none)"] : unseen.map { "- \($0.kind.rawValue)\($0.step.map { " " + $0 } ?? ""): \(line($0.text, 600))" })
        lines += ["", "Rules:",
                  "- Every message of the user gets a plan_update in that turn: the goal, done-when and steps, then dispatch; or, when it "
                  + "needs no work or cannot be done, plan_update {why} alone to record why. An answer that changes nothing is reminded once, then sent to the user.",
                  "- Never give the user commands to run or ask the user to commit, test or push: agents change, commit and test, and ship pushes.",
                  "- Keep each step small, with a narrow scope (paths, folders ending in /, globs). Steps whose scopes do not overlap run "
                  + "at the same time, each in its own work tree from the main HEAD: dispatch each of them. Overlapping ones are refused until the other is merged.",
                  "- A main step (add {main: true}) works in the main work tree itself and runs alone: use it to finish uncommitted work "
                  + "left there (a work tree from HEAD cannot see it, and merge and ship refuse a main work tree with uncommitted changes) "
                  + "and for a small change that needs one step. Its agent commits on main and runs the full test; merge then marks it done.",
                  "- Whenever a place may be free (an agent just ended), dispatch every planned step that can run now in this turn; do not leave it for later.",
                  "- A step that failed twice cannot be handed out again: change the plan (a new, different step) instead.",
                  "- A step in review: read_report (and step_diff), then merge it (that makes it done), or plan_update edit {id, state: planned} "
                  + "with what to fix. Merge refuses files outside the scope; with conflicts, mark it planned and dispatch it again.",
                  "- plan_update needs a why. The goal and done-when change only in a turn the user's message began.",
                  "- Do not ask the user what you can decide. When every done-when is met and every step is done or dropped: "
                  + "ship (it runs the full test and pushes only the SHA that passed; you are woken with the result).",
                  "The whole plan: " + ledgerFile]
        return lines.joined(separator: "\n")
    }

    // The agent's message: one step, its scope and the goal it serves (the rules come with agentNote).
    public static func agent(_ step: LedgerStep, ledger: Ledger) -> String {
        var text = "Goal of the plan: \(ledger.goal)\nStep \(step.id): \(step.title)\n\(step.brief)\n\nScope (change only these): "
            + (step.onMain ? "the whole repository" : step.scope.isEmpty ? "(none given: change nothing, report what you would change under outside)" : step.scope.joined(separator: ", "))
        if let failure = step.lastFailure, step.attempts > 0 { text += "\nThe last try failed: \(failure.prefix(600))" }
        if let tree = step.tree { text += "\nYou work in this step's own work tree (\(tree.path), branch \(tree.branch)); commit there. The main work tree is read only." }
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
    A project coordinator handed you one step of its plan. Do only this step and stay inside its scope; write what must change
    outside the scope under "outside" instead of changing it. Commit with git_commit when it works; do not push (there is no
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
