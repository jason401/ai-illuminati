# Agent copies: what a new work tree gets

Blank-room agents (order place "copy"), sub-rooms (delegate_plan) and coordinator steps each work in their own Git work
tree under the app folder's `worktrees/<repo hash>/<split>-<n>` on branch `sub/<split>/<n>`. All of them are made by
`SubWork.create` (AIProjects). Right after `git worktree add`, outside the repository's refs lock, `CopySetup` prepares
the copy from two optional files in the main work tree's root. Neither file: nothing happens.

For blank rooms, this time counts as folder preparation in `ProjectActivity.folders` ("Preparing folders"). The app
therefore does not restart for an update while a copy is being prepared.

## `.worktreeinclude`

Gitignore-style patterns (`!` negation, `dir/`, `**`) for ignored files to bring into the copy, for example:

```
.env.local
config/local.json
models/
```

- A file is copied only if it is untracked, matches a pattern (`git ls-files --others --ignored --exclude-from`), **and**
  the repository's own rules ignore it (`git ls-files --others --ignored --exclude-standard`). Tracked files are skipped because they are already in the copy, and
  untracked files that are not ignored stay out.
- Files are copied with `clonefile` (APFS copy-on-write), or with a normal copy if cloning fails. A file that already
  exists in the copy is not overwritten.
- These entries are refused: paths containing `..` or `.git/`, a folder on either side that resolves outside its tree,
  anything other than a file or a symbolic link, an absolute symbolic link (from the copy it would point back at the
  main folder), and a relative link whose target leaves the project. A relative link inside the project is copied as a
  link.
- At most 5000 files are copied. The agent's brief lists refused entries.

## `.ai-illuminati.json` → `worktreeSetup`

```json
{ "version": 1, "worktreeSetup": ["npm ci", "cp .env.example .env"], "worktreeSetupTimeout": 900 }
```

- One command or a list of commands. The commands run once, in order, in the new copy, in a login zsh (`zsh -lc`)
  with the guarded environment: no inherited Git or GitHub credentials, and the app's Git and rm shims. The first
  failing command stops the rest. `AI_ILLUMINATI_PROJECT_ROOT` is the main work tree and `AI_ILLUMINATI_COPY` is the copy.
- `worktreeSetupTimeout` is in seconds (default 600, at most 3600) and covers all the commands together.
- The output goes to `<copy's git dir>/ai-illuminati-setup.log` (`git rev-parse --absolute-git-dir` in the copy). The
  log stays out of the copy's work tree, so the copy stays clean, and it is removed with the copy.
- A failed setup, or one that ran out of time, never deletes the copy. The order starts anyway, and the agent is told
  the setup failed along with the last lines of the log (`SubWork.Tree.setupNote`). A blank room also shows the note
  in its room. A sub-room gets it in its first question. A coordinator step gets it in its brief.
- The command comes from the project's own file, so anyone who can commit to the project can change it, including an
  AI. The guarded environment limits what it can reach. It is not a sandbox.

## Cleanup

A finished copy stays until its work is in main; then the app removes it by itself (`OpenRooms.tidyCopies`, Git steps in
`SubWork.state`/`tidy`/`strays`). It runs after each push from the main folder (a project turn's `git_push`, a blank
room's `push`), at app start after the orders left running are settled, and when the coordinator dock loads (at most once
per 10 s), off the main thread.

- State of an ended order's copy (`SubWork.CopyState`): `inMain` when its branch tip is an ancestor of main and the copy
  is clean; `superseded(commit)` when the tip is in main and every uncommitted or untracked file equals main's content
  or a main commit after the copy's base (a link, folder or submodule never matches); else `open`. Any Git error is
  `open`, so nothing changes. `inMain` and `superseded` are recorded on the order (`CopyDecision.alreadyInMain`,
  `.superseded`): the dock's "Review finished copy orders" list then folds the order into its collapsed 기록 (Record),
  as merged and discarded ones. A failed or stopped copy that is still `open` stays, first and marked
  "실패 · 남은 변경 있음"; nothing of it is removed.
- Removal (`SubWork.tidy`) of a decided copy (in main, superseded, or merged on its card), and of a done or dropped
  coordinator step's copy, needs: the state not `open` against the main HEAD and against the pushed main
  (`origin/<branch>`), no open order that may use it (its own runs, a waiting "own" order in its room, an order working
  in its folder), no running seat or job in it, and its folder inside the app's data folder. First a backup ref
  `refs/ai-illuminati/tidy/<uuid>`: the tip, or for a dirty copy a commit of the whole folder (tracked and untracked,
  `.gitignore` respected) on its HEAD, made through a temporary index so the copy's index never changes. Then the
  folder (`git worktree remove`, `--force` only after that snapshot), then the branch, as Discard. Its seat gets no new
  order; the next one makes a new copy.
- Work trees made by hand: from `git worktree list`, only those inside the app's data folder
  (`~/Library/Application Support/AI Illuminati/…`, e.g. a chat's files folder) that no record names, whose folder is
  over an hour old (a copy being made has no record yet), clean, merged and pushed; same backup first. A work tree
  elsewhere is never touched, nor the main work tree or its branch.

## Auto merge

With Settings → Chat → "사본 작업 자동 합치기" on (the default), the app merges finished copy work into main by itself
(`CopyAutoMerge` in AIChat, Git steps in `SubWork`). The app runs one fixed sequence; no AI decides any step.

- When: a copy order's run that ended done (`OpenRooms.finish`), and a sub-room part that reported once its turn ended
  (`SplitScheduler.splitTurnEnded`). A run with a decision already (merged, discarded, changes requested), or a copy another
  open order will still work in, is left alone. One copy at a time in the app; the repository's locks guard the rest.
- Serial work goes on in one copy (`OpenRooms.continuation`, `RoomOrder.continues`): a copy order with one agent whose
  `after` is exactly one copy order that ended done (one agent, copy undecided, not held, not being merged, and no other
  order waiting for or working in it) runs in that order's copy. The earlier copy then waits in no line ("#F가 이어서 작업
  중" on its card and dock row); the chain's last order merges it once (one test). The later order failed or stopped: the
  copy goes in line as the earlier one alone, with what the later one left in it.
- Checks first: the chat (the coordinator, or the split's main room) is in full auto (the test runs the copy's own code
  outside the AI's sandbox, which otherwise needs the user's card); no "Request changes" on the copy; the copy has no
  uncommitted changes; a sub-room changed no file outside its part (`SubWork.outside`); main's `.ai-illuminati.json` has a
  `test` command (`SubWork.untestable`). A copy with nothing beyond main is recorded as already in main (never held).
- Then the latest main goes into the copy (`SubWork.takeMain`). Conflicts go back once to the same AI in the same copy: a
  sub-room as `delegate_resync` does, a copy order as a new order given by the app (`place: .of(n)`, posted by
  "AI Illuminati"); its end tries again. A copy goes back at most `CopyAutoMerge.fixLimit` (2) times, conflicts and failed
  tests together (`Run.fixes`); after that the merge is aborted in the copy and the user decides.
- The project's `test` command runs in the copy (`SubWork.test`, through `ProjectCommands`: one at a time per repository,
  the guarded environment), only when the copy's `.ai-illuminati.json` is byte for byte main's.
- Passed: `SubWork.mergeTested` merges the tested tip into main only onto the main HEAD the copy took in, with the card's
  Merge checks (main folder free, branch main, clean, no job, the copy clean and unchanged since its test), `--no-ff`.
  A busy main folder (another job writes it, a job runs in main or the copy) is waited for there, asked again every
  `lockGap`, with "main이 비면 합칠게요" on the job (`MergeProgress.waiting`), up to `mainWait` (30 min). Main moved
  meanwhile: back to taking main in and testing, once; more passing blocks run the whole sequence again after `waitGap`.
- After the merge the card records `CopyDecision.autoMerged(<merge commit>)` with "되돌리기" (Undo): `SubWork.revertMerge`
  makes a new commit with `git revert -m 1` on a clean main, aborted if it does not apply; never a reset. The dock keeps its
  list (folded) for a day after such a merge so Undo stays in reach. Nothing is pushed: the coordinator hears the merge
  with the order's result (its wake waits while the sequence runs) and has it pushed; a split's main room gets its join
  turn once no part is being merged. Once pushed, the cleanup above removes the copy.
- What is left is a `CopyHold` on the run or part (`RoomOrder.Run.held`, `Split.Part.held`; a string from before reads as
  C) of one of three kinds (`CopyHold.kind`, by the reason's first line): A wait (busy, main or the copy moving,
  `index.lock`) — the app waits it out, no card, the user's after `mainWait`; B fix (a test that failed again on its rerun,
  unresolved conflicts, uncommitted copy changes, files outside a part, main's own uncommitted changes) — back to the copy's
  AI as conflicts are (`CopyAutoMerge.fixAsk`), main's side to the coordinator, then the user's after `fixLimit`; C user
  (not full auto, changes requested, no test command, a changed config, main not on main, a cap reached, anything not
  known). Only C is an inbox row with Merge, also on the iPhone (`InboxCheck.copy`, `CopyAutoMerge.waiting`). Going in
  line clears the holds of every run in that copy. The coordinator's `copy_retry(order)` (`CopyAutoMerge.retry`) runs the
  sequence again; an AI never merges. The switch off: cards as before, nothing recorded. Discard and "restore files to
  before this turn" stay the user's.
- Kept across a restart: a copy order's run in line carries `inLine`; at launch (`OpenRooms.recover` → `requeue`) it goes
  in line again and is tested from the start (`restarted`, said in the coordinator's result); its news waits meanwhile.
- The update waits: a copy in line or running counts as work (`OpenRooms.mergeJobs` → `ProjectActivity.merges`), so the
  updater holds its swap ("자동 merge N") until the line is empty; quitting cancels the tests (`CopyAutoMerge.cancelAll`).
- Live progress (`MergeProgress`, `MergeProgressViews.swift`; memory only): the coordinator's dock shows a card per job
  even with no order open: six steps (in line, checking, taking main in, testing, merging, done), the test's `[n/m]` stage,
  the test last seen (its name comes about every minute from the test's heartbeat, so it is labeled so), time so far and
  the time left from past runs (p50, tooltip p90; no past run: an indeterminate bar; past the estimate: 99% and "taking
  longer than expected"), and the place in line with the work ahead. "Show log" opens the last 200 lines (`MergeLog`:
  copy, pause scroll; its 0.5 s timer runs only while the log is on screen). Only `MergeRow` and the compact line use a
  1 s `TimelineView`; the sidebar sees counts only. A copy's own card (`CopyReview`) shows the same as one line and keeps
  its buttons locked. The iPhone's coordinator row shows one line (phase, stage, time; `RemoteChats.mergeStatus`); the log
  never goes to the phone. A conflict that cannot be sent back ends as held (the card stays with the reason).
