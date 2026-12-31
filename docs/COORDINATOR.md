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

## Stage 2: the ledger and the chat connection (no screen uses them yet)
`app/modules/AIProjects/Coordinator/`:
- `Ledger` (goal, done when, steps, decisions, events, paused). A step's state changes only through `Ledger.move` along
  planned→running, running→review/failed/planned (usage limit, busy project), review→done/planned, failed→planned,
  planned/failed→dropped.
- `LedgerStore`: `<support>/coordinator/<SHA-256 of the project's groupKey, 16 hex>/ledger.json`, outside the repository.
  `update` reads, changes and writes whole (atomic) under one lock and writes `ledger.md` beside it. Over 200 decisions or
  500 events the oldest go to `ledger-archive.jsonl`. A file that does not read is renamed `ledger.broken-<time>.json` and
  `load` returns nil; it is never written over.
- `AgentReport.parse`: the last `[report] … [/report]` block of the agent's answer (status, commit, changed, tests, unsure,
  outside); no block or an unclosed one is `unknown`; the last 8000 characters are always kept in `raw`.
- `AgentCheck.compute`: commits after the step's base, files changed, those outside the scope, uncommitted work, from Git.
  `Scope.matches` is the sub-rooms' owned-file rule (`SubWork.owns`): a path, a folder ending in `/`, or an fnmatch glob in
  which `*` crosses `/` (no FNM_PATHNAME). An empty scope owns nothing.
- `CoordinatorChats` (the chat side, as `TodoChats`) and `CoordinatorCenter`: `register(run:room:step:project:)` before an
  agent's turn starts, `run(room:)` read by RunPolicy, `cancel` when the start was refused, `finished(room:run:)` passes the
  end to `onFinished` once and only for the registered run; `store(project:)` and the published `ledgers`.
- `CoordinatorBrief.agentNote`: the agent turn's rules (one step, scope, commit only, no full test, the report block).

`app/modules/AIChat/CoordinatorChatsApp.swift`: agent chats are project chats with `Conversation.coordinatorAgent`
(coordinator room, step), folded under the coordinator chat (`sidebarParent`) and never asking the user
(`canRequestInput`). `dispatch` picks the lead (and a reviewer only when the step asks) like a TODO's crew, registers the
run, then starts a work turn with the brief and `agentNote`; a refused start leaves nothing registered. `freeAgentSlots`
keeps two answering places for the user's chats. The turn's end is passed on by `RunScheduler.runFinished` after the
place is free and before the queue starts the next message (`ActiveRun.coordinatorRun`, set right after launch).
