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
