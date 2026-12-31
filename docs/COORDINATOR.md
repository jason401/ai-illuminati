# Project coordinator

A project's coordinator is one continuing chat that tracks independent work items in a project ledger, hands steps to agent chats (each in its own work tree),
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

## Stage 2: the ledger and the chat connection
`app/modules/AIProjects/Coordinator/`:
- Ledger v2 stores each request as a WorkItem with an ID (W1, W2, …), goal, doneWhen, state and creation date.
  The items list holds active and shipping work. Shipped work moves to history. Each step names one item and has a
  project-wide ID. Decisions name their item, except for conversation notes. A v1 goal, criteria or outstanding steps
  become W1, using the last update as the creation date. Empty v1 plans stay empty. Existing history stays readable
  even without item IDs. The next save writes v2. The read-only goal accessor supports single-item clients.
  A step's state changes only through Ledger.move along
  planned→running, running→review/failed/planned (usage limit, busy project), review→done/planned, failed→planned,
  planned/failed→dropped.
- `LedgerStore`: `<support>/coordinator/<SHA-256 of the project's groupKey, 16 hex>/ledger.json`, outside the repository.
  `update` reads, changes and writes whole (atomic) under one lock and writes `ledger.md` beside it, including a short
  History section for the last ten archived items. Beyond 200 active decisions, 500 events or 50 archived items the oldest
  entries go to `ledger-archive.jsonl`. A file that does not read is renamed `ledger.broken-<time>.json` and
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

## Stage 3: the coordinator chat and one round (behind the switch)
- `Conversation.coordinatorOf` (the project's groupKey) marks the project's one coordinator chat; `Discussion.openCoordinator`
  opens it or makes it in full auto with an empty ledger (a ledger left from a deleted coordinator chat moves to the new one).
  Off, it answers like any project chat (`RunFacts.coordinatorChat` needs the switch).
- Its every turn reads only: `startTurn` answers it as one AI's view (`forced: .one` → the opinion view: no project run, lock,
  backup or Git writes) and gives it `CoordinatorBrief.prompt` (role, each item’s goal, completion criteria and steps, the last 10 decisions,
  the events it has not seen, the rules) instead of the opinion note. The app marks displayed events seen.
- For an independent request use plan_update with new_item {goal, done_when}, add and why. For a follow-up use
  item (e.g. W2) and add, edit or drop. A cross-item edit or drop rejects the whole update. Only user turns may
  create items or change their goals or completion criteria. Older clients can supply a top-level goal to start an
  empty plan. Questions and discussion need no work item. Project-wide dispatch limits and overlapping scopes
  apply across items. The agent receives only its item's goal. To cancel an item in a user turn, provide item,
  drop_item=true and why. Resolve running and review steps first. The cancelled item moves to history without a
  test or push. Existing commits and work trees stay intact.
- `CoordinatorLink` (AIProjects, listed by ToolHub) gives that chat, on its open turn, as a member, with the switch on:
  `ledger_read`, `plan_update` (why required; goal and done-when only in a turn the user's message began, decided `by: user`;
  title/brief/scope/review only for planned or failed steps; `state: done|planned` only from review, done only with a commit
  after the base and nothing outside the scope), `dispatch` (planned or failed, fewer than 2 attempts, no overlap with running or unmerged review steps,
  a free agent place; base = HEAD; the step's agent chat is reused while it exists), `agent_status`, `agent_stop` (stopping;
  running until its end is seen, then planned), `read_report` (report and `AgentCheck`, warnings first), `step_diff` (fixed
  `git diff`/`log --oneline`/`show --stat` with a sha range, paths inside the project, 20000 characters). Named `step_diff`,
  not `git_diff`, so it never shares a name with GitLink's tool.
- `CoordinatorScheduler` (AIChat, on the host Discussion): an agent's end goes through `CoordinatorCenter.settle` (out of
  usage → planned, woken after the first reset; busy project → planned, woken when a chat ends or after 60 s; stopped →
  planned; done report with a commit → review; anything else → failed, attempts + 1) and wakes the coordinator with a turn
  that starts with `CoordinatorBrief.wakeMark`. Each step event names the work item and step. Stall counts and wake batching remain per ledger. When agents finish during an answer or several finish at
  once, one turn follows. The second failure of a step puts a needs-you line on the coordinator chat's woken turn. Three
  woken turns in a row that change nothing (no plan_update, dispatch or agent_stop, no agent running) pause it
  (`Ledger.paused = "no progress"`) with a needs-you line; the user's next message lets it go on. A woken turn after
  which no agent, ship, timer or busy wait is left to wake it (and the plan is not shipped) puts a needs-you line
  on the chat at once ("waiting for you" with the start of its answer), so a coordinator waiting on the user shows in the Inbox. After a restart each
  running step is registered again (still answering), settled from its last answer (ended meanwhile) or lost (failed, not
  counted), then the coordinator is woken once.

## Stage 4: the push gate, the plan panel and the switch (v1)
- `ProjectCommands` (AIProjects): `prepare` reads a registered command and the bytes of `.ai-illuminati.json` and stamps the
  work tree, the caller approves, `run` checks both again and runs it one at a time per repository. project_run uses it
  unchanged in behavior.
- `CoordinatorShip.ship` (the coordinator's `ship` tool starts it on a background queue and returns at once): every step
  of the requested item done or dropped → repository lock → main or a feature/fix/codex branch, no half merge, clean tree → HEAD recorded → the
  `test` command (a card unless the coordinator chat is in full auto) exits 0 → HEAD and the tree unchanged →
  `GitLink.pushVerified` pushes exactly that SHA and checks the remote has it. Any failure pushes nothing. Every result is a
  `gate` event and `onGate` wakes the coordinator. A project without a `test` command is refused with how to register one.
- Give ship the item ID. A project runs one ship at a time. During a live gate the coordinator
  can plan other items and dispatch steps in separate work trees. A new tree branches under the gate's main
  work tree lock and the Git refs lock. Main steps, merges and another ship wait for the gate to finish.
  Check any running or in-review main step first. The tested HEAD includes all work already merged into main,
  including commits from other items. After a verified push the app archives only the requested item, its steps
  and decisions with the tested SHA and date. Other items and their work trees stay in place. A failed gate keeps
  the item for retry. The result wake names the item so the coordinator can ship the next ready one.
- CoordinatorDock shows one independently expandable row per live item above the message box. Each row gives
  the ID, completed / non-dropped steps and goal. Expand to see completion criteria, steps, agent links, commits
  and the last three changes for that item. Stop project work stops all agents and the gate. With no active work
  the rows disappear. Storage and recovery warnings remain available. Sidebar agent rows use Ledger.anyStep to
  look up the final state in active steps and then retained history. CoordinatorBrief.eventLabel gives the
  scheduler and prompt the same item and step labels.
  Preview with CHAT_COORDINATOR_OPEN=1 and tools/tests/render_chat.sh <out> --coordinator.
- Settings ▸ AIs working together ▸ "Coordinator (experimental)". On, the project folder's menu has "Open Coordinator"
  (`Discussion.openCoordinator`). The coordinator chat is first in its project with its own icon; its agent chats are attached
  like sub-rooms (`meetingOf` with `coordinatorAgent`): listed under it with their step's state, read only for the user,
  deleted with it. Off: no panel, no tools, no wakes; agent turns already running finish; the ledger files stay.

## Stage 5: steps in their own work trees, at the same time
- `dispatch` makes the step its own work tree (`SubWork.create`, split `co-<coordinator chat>-<step>`, branch
  `sub/<split>/<n>` with the next free n of 9) from the main HEAD, under the main work tree's lock (another chat writing the
  project refuses it), and reuses it on the next try. Its agent chat writes only that tree (`CoordinatorChats.attach`; the
  main repository and shared folders stay read only, as for a sub-room, so agents never lock each other out). The step's
  base is where its branch meets the main HEAD.
- Steps run at the same time when their scopes do not overlap (`Scope.overlaps`: paths and folders inside one another,
  a glob by its literal start; it errs on the side of overlap). A step whose scope overlaps a running step, or one in review
  that is not merged yet, is refused until that one is merged. At most `Ledger.mostRunning` (9) run; the answering places
  limit it first, two always kept for the user's chats.
- The agent's end is checked in its tree (`AgentCheck.of`: commits after the base, changed and outside files, uncommitted
  changes there). A step in review becomes done only by `merge`: `SubWork.merge(strict: true)` under the main work tree's lock
  refuses files outside the scope (nothing merged) and a main work tree with uncommitted changes; conflicts with main are
  recorded on the step (`conflicts`) and nothing is merged; marked planned and dispatched again, main is merged into its tree
  first (`SubWork.resync`) and the agent's brief names the files with conflict markers. Merged: `merged` = the new main HEAD,
  done. `plan_update state: done` stays only for an older step without a work tree.
- After a passing ship only the shipped item's merged and dropped steps' work trees and branches go (`SubWork.remove`: only when their
  work is in the pushed main, so a dropped step's own commits stay on its branch). History keeps the path and branch
  for any tree the cleanup did not remove.
- `step_diff` ranges: a hex sha or `HEAD`, each with `~n` or `^`, alone or `a..b` (models write `HEAD~3..HEAD`).

## After real use (2026-12-31)
The first real coordinator turn ("Codex stopped half way: finish it", 25 files staged on main) answered like an opinion and
handed the user commands: no step could see work left uncommitted on main, merge and ship refuse a dirty main, and nothing
caught an answer that changed nothing.
- Main steps: `plan_update add {main: true}` makes a step without a work tree (`LedgerStep.main`, scope `*`, so it overlaps every
  other step and runs alone). `dispatch` points its agent chat at the main work tree (`CoordinatorChats.attachMain`); its work
  turn takes the project's lock like any work turn (another chat writing the project: busy, planned again). Its base is the main
  HEAD and what is left uncommitted there is part of its work; its agent finishes and commits it, then runs the full test.
  `merge` on a main step checks its commit is on the checked-out branch and the work tree is clean, and marks it done.
- The coordinator's brief names the main work tree's state (`CoordinatorScheduler.mainState`: clean, or the uncommitted and
  staged files). Agents finish uncommitted work with a main step. The coordinator never hands the user commands to run.
- Answer questions and discussion directly. Use `plan_update` for work requests, then dispatch. An unchanged user turn
  triggers no reminder or needs-you line. The three-wake stall rule still applies to turns started by the app.
- One `plan_update` records one reason for all its changes, including goal, done-when and added steps together.
  A `why` alone optionally records a note. Notes between goals move to `ledger-archive.jsonl` when the next plan starts.
  Consecutive decisions for the same item with the same `what` and `why` are stored once.
- Each coordinator turn's record ends ("작업 기록") with the tools its AI was offered and called, or why they were not listed
  (`CoordinatorCenter.takeTrace`). `testChatThroughCLI` checks the real launch: the CLI's tool list from the app's socket has
  the coordinator tools and its plan_update reaches the ledger.
- `ProjectCommands` remembers a `test` that exited 0 on a clean work tree whose HEAD did not move (per work tree, 6 h, same
  config bytes); in full auto `ship` pushes exactly that SHA without running the same test again (the gate event says so).
- The turn's route note is "Coordinator · plan", and its answer has no "ask the others" or "run as work" links.
Tests: `testCoordinatorMainStep`, `testCoordinatorNudge`, `testChatThroughCLI` (coordinator part). Preview:
`CHAT_COORDINATOR_EMPTY=1 zsh tools/tests/render_chat.sh <out> --coordinator`.

## Shared files
Files many steps each add a line to (the changelog, `docs/USAGE.md`, the test lists) are listed in
`tools/coordinator_shared.txt`: one repo-relative file per line, `#` starts a comment. Two scopes overlap only somewhere
other than these: the same listed file on both sides does not count, but a folder or glob holding it still does (it covers
other files too), and so does the same unlisted file. Only exact files count: folder and glob lines are ignored and `dispatch`
names them. `dispatch` reads the list from the main work tree each time (no file: nothing shared), so editing the list needs
no restart and is a normal commit. `merge` is unchanged: still strict about the scope, and a real conflict in a shared file is
recorded and the step goes back to planned, its agent resolving it against main on the next dispatch.
Tests: `testCoordinatorSharedFiles` (run by `testCoordinatorScopeOverlap`).

## Widening a scope mid-work
An agent that finds it needs one more file calls `request_scope {paths, why}` instead of stopping to write it under
`outside:`. Only an agent of a step in its own work tree gets the tool (`GitLink`, next to `git_commit`; a main step's scope is
already the whole repository). The app decides at once, without waking the coordinator's AI (`CoordinatorLink.widen`):
- refused: a broad path (`''`, `.`, `/`, `*`, `**`, any glob with `**` or starting with a wildcard), Git's own files (`.git…`),
  a path leaving the project; one that overlaps the scope of another running or unmerged in-review step of any item, by the
  dispatch rule with the shared files exempt (the list read from the main work tree), the reason naming the step and the path
  pair; a fourth widening of the same step (`Ledger.mostScopeRequests`, counted in `LedgerStep.scopeRequests`). Paths already
  in the scope change nothing and do not count. A refusal tells the agent to list the files under `outside:` instead.
- allowed: the paths join the step's scope in the ledger (one save, so a dispatch at the same time sees it), with a `dispatch`
  event ("S8 scope widened: X — why": the terms of its handout changed; no kind of its own, so the public API stays) the
  coordinator reads under "New events" on its next turn, and a decision by `app`.
`merge` reads the step's scope from the ledger, so its strict check accepts the added files, and the commit warning no longer
names them (it suggests `request_scope` for the others).
Tests: `testCoordinatorRequestScope` (run by `testCoordinatorScopeOverlap`).

## Recovery, cancellation and handoff

The project ledger is local. Sharing a conversation exports text without a coordinator identity, workspace binding
or run ID. The hidden agent rooms stay local. Deleting a coordinator removes its child chats. The separate project
ledger (including excerpts of requests and reports), archive and unmerged Git work can remain on disk. A new coordinator
for the same project adopts the retained plan in a paused state. Check the retained work before sending a message.

- Each agent handoff records its run UUID on the step and the agent turn. A stale result cannot complete a newer
  step. Old steps without a checkout can use the legacy time check. Agent report verification and work tree
  inspection run on the tool or utility queue. Only results for the same room, step and run can settle.
- The plan panel offers Retry after a storage failure. Retry checks that the current ledger can be saved and
  rechecks interrupted work. It cannot reconstruct an arbitrary edit that never reached disk. Preserve the
  ledger folder before manually restoring a corrupt file. A ledger with an unknown version or project is rejected.
  A malformed one is quarantined under ledger.broken-*.json. The Markdown rendering is only a convenience copy.
- Stop project work pauses the plan, cancels current agent runs and signals a pending ship. Turning the feature off
  leaves running agents to finish and cancels pending ships. If the active project, permission or destination changes,
  the gate refuses to push. A separate Git push URL requires manual reconciliation. Cancellation cannot recall a
  push already accepted by a server.
- A merge or ship in progress is written to pendingOperation. After an interruption, inspect git status,
  git log, git worktree list and the remote branch before acknowledging the operation. If a merge is unfinished,
  resolve it first. Compare the recorded commit to the local and remote history. Acknowledging clears the marker
  and leaves the plan paused until a new message. It performs no Git operation.
- Update replacement waits for unsaved data and background shipping. Quit retries chat saves and offers a return
  to the app if there are unresolved writes or a ship is still running.

Regression entry points are testLedgerStore, testCoordinatorRestart, testCoordinatorShip, testCoordinatorScopeOverlap,
testCoordinatorParallel, testCoordinatorMainStep, testCoordinatorNudge and testDeviceSync. Set AI_ILLUMINATI_COORDINATOR_SAMPLES=1 to run six extra fake-model
comparisons under testCoordinatorParallel. Only temporary local repositories are used.
