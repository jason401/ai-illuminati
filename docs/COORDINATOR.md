# Project coordinator

A project's coordinator is one chat that keeps the project's plan (the ledger), hands one step at a time to an agent chat,
reads what the agent did (checked again with Git) and changes the plan from it. Settings ▸ Collaboration ▸ Coordinator
(`coordinatorEnabled`, off by default); off, the app works as before. Built in stages; this file grows with them.

## Stage 1: one place for a turn's run rules
`app/modules/AIChat/RunPolicy.swift`. A turn's kind (`TurnOrigin`: user, goal going on, TODO, sub-room, coordinator's agent,
coordinator) and its rules (`RunPolicy`) come from the chat's state, read once (`RunFacts.collect`) by `startTurn` and
again by `ProjectSoloRun` with its run. Every judgement that read the state inline (TODO run, the turn's push, sub-room,
split note, goal, the TODO's goal, the review base, needs-you) reads the policy now.
`testRunPolicyMatchesLegacy` compares it with the rules as written at ae701603 for every combination of the facts.

A coordinator's agent (`.coordinatorAgent`): app work like a TODO's run (no steering, no waiting, no automatic review,
meeting or judged route), no push at the turn's end, no sub-rooms, no goal, no needs-you. Its `ProjectRun.coordinatorRun`
leaves git_pull/git_push/git_publish_stable/git_branch/git_switch out of its tools and refuses them by name: it commits
only, and the coordinator's push gate pushes.
