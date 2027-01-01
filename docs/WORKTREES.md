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
