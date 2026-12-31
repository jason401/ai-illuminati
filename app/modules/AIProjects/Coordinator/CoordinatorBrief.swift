import Foundation

// What the coordinator's agents and the coordinator itself are told (docs/COORDINATOR.md). The coordinator's own prompt
// comes with stage 3; the agent's rules are fixed here, so every agent turn gets the same ones.
public enum CoordinatorBrief {
    // Added to every agent turn (the turn's extra): one step, commit only, the report block at the end.
    public static let agentNote = """
    [Coordinator's agent]
    A project coordinator handed you one step of its plan. Do only this step and stay inside its scope; write what must change
    outside the scope under "outside" instead of changing it. Commit with git_commit when it works; do not push (there is no
    push tool: the coordinator pushes after the full test). Run test-quick and the tests for what you changed, not the full test.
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
