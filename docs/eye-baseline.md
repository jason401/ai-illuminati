# Eye baseline (M10) and the Kamil comparison (M12)

Status 2026-12-26: **not measured yet.** Both runs take over this Mac's screen, mouse and microphone for hours, need
Accessibility, Screen Recording and Microphone for the build that runs them, and spend the personal subscriptions Eye
uses. Only the user can start them. Everything they need is ready; this page is what to run and how to read it.

## M10: what the baseline is

Eye as of `01ed65e` (the plan's starting point, before the v3 changes), with Haiku, Sonnet and Terra (ChatGPT), each on
all 40 tasks of `tools/bench/eye_tasks/tasks.json` twice: 240 runs. A run is judged by its end state
(`tools/bench/eye_tasks/judge.py`), not by what Eye says.

The branch `eye-baseline-01ed65e` (local, commit `93df9eb`) is `01ed65e` plus only the runner's door into Eye
(`AIEye/EyeBenchInbox.swift`, one line in `EyeController`) and the bench tools. No Eye behaviour of the baseline changes.
The same 240 runs on `main` afterwards show what v3 changed.

```sh
# 1. Build the baseline candidate (the installed app is not touched; quit it before running the candidate).
git worktree add /tmp/eye-baseline eye-baseline-01ed65e   # once; the branch is local
cd /tmp/eye-baseline && zsh tools/build_app.sh --stage
# 2. Start the candidate (Eye may stay off; EyeBenchInbox turns it on automatically once the user has granted Accessibility,
#    Screen Recording and EyeConsent for the accounts once).
# 3. An empty folder of your own as the runner's inbox, named to the app (the runner never writes the app's settings):
mkdir -m 700 /tmp/eye-inbox /tmp/eye-results && defaults write local.aiilluminati eyeBenchInbox /tmp/eye-inbox
# 4. Per model: the smoke run (each kind's first task) and then all 40 tasks twice; haiku-1.json, haiku-2.json, each
#    rewritten after every task. baseline.sh passes --model <label> in request.json without changing Eye's saved menu choice.
#    No chat answer may use the Mac tools meanwhile: one holds the mouse until it ends. From a chat, start baseline.sh with
#    `job_start(..., wake: true)` so the app wakes the AI when one model ends to read logs and start the next.
zsh tools/bench/eye_tasks/baseline.sh haiku /tmp/eye-results
#    then sonnet and terra with the same command (no menu switch needed):
#    zsh tools/bench/eye_tasks/baseline.sh sonnet /tmp/eye-results
#    zsh tools/bench/eye_tasks/baseline.sh terra /tmp/eye-results
#    One run by hand:
#    python3 -B tools/bench/eye_tasks/run.py --inbox /tmp/eye-inbox --model haiku --label haiku --out /tmp/eye-results/haiku-1.json
# 5. Afterwards:
defaults delete local.aiilluminati eyeBenchInbox
# 6. The table below, with main's report tool (from the main checkout; --labels for the causes read from traces):
python3 -B tools/bench/eye_tasks/report.py table /tmp/eye-results/*-[0-9].json [--labels /tmp/eye-causes.json]   # not the smoke files
```

A task whose setup or end state the runner could not handle is a runner error and the run goes on. Another answer
holding the screen, or Eye not taking the request, is retried from a fresh start (`--busy-wait`, `--busy-limit`); a reply
after `--timeout` counts as slow and is still awaited (`--grace`). `run.py` reads Eye's `ready.json` (written every 1 s)
and stops within ~10 s (`--ready-wait`, exit 3) if Eye is not watching the inbox or cannot start. Only no reply at all,
or Eye failing to start, stops the run (exit 3: Eye may still be acting); that file then has fewer than 40 measured
tasks, which the table lists under "Still missing". Each file
counts as one run, so run it again whole. A task that changed the Mac's own appearance, Dock, scrolling, clock or volume
fails, and the runner puts the old value back.
`report.py diff before.json after.json` lists the tasks whose result changed, e.g. the baseline against `main`, and
the tasks measured in only one of them (then the comparison is incomplete and it exits 1).

Optional during the runs: `defaults write local.aiilluminati eyeTraceEnabled -bool true` keeps each step (request,
controls, the prompt, the answer and the screen sent, 0600, gone after 7 days, never for mail, messages, notes, calendar
or a password field) for `tools/bench/eye_replay.py --trace`. Turn it off with `defaults delete ... eyeTraceEnabled`.
`main` builds have it; the baseline branch keeps only `01ed65e`'s shorter trace.

## M10: how a failed run is classified

Each failed run gets one cause, the first that applies, from its result JSON (`status`, `error`, `steps`), the
judge's reasons and `~/Library/Logs/AI Illuminati/eye.jsonl` (lane, step times). `report.py` applies the rules a
result row alone shows (false done, blocked, slow, repeats by the step limit) and marks the rest `unclassified`; a
person's reading of the trace goes into `/tmp/eye-causes.json` (outside the results folder) as
`{"haiku-1|browser-03-ginzton": "wrong_target"}`. Runner errors (a missing page, a busy inbox) are listed apart and
never counted, with or without a label:

| Cause | Sign |
|---|---|
| False done | `status` finished, the judge fails it |
| Wrong target | a click on another control than the task's (judge reason names the control) |
| Input lost | typed text missing or in another field |
| Repeats | the same action again without a change, or the goal's call limit |
| Misread | the model's line names a control or text that is not on the screen |
| Blocked | a card, a sign-in or a dialog the task did not expect |
| Slow | the reply came after the runner's `--timeout` (no reply at all stops the run and is a runner error) |

Report per model: right / 80, the cause counts, false done over the runs Eye called finished, and from eye.jsonl the p50 of decision, settle,
capture, marks, the call's launch/first/result/exit and execution (M2 fields), and for the 7 voice tasks speech end →
first action (`speechMS`).

| Model | Right /80 | False done | Wrong target | Input lost | Repeats | Misread | Blocked | Slow | Step p50 s |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Haiku | — | — | — | — | — | — | — | — | — |
| Sonnet | — | — | — | — | — | — | — | — | — |
| Terra | — | — | — | — | — | — | — | — | — |

## M12: Kamil comparison

The same everyday sentences (`tools/tests/eye_intent.swift`, the 40 everyday rows, English) and the same practice pages
(`tools/bench/eye_pages`), once through Kamil's Skyfall 0.4.0 and once through Eye (`main`, rules and the Mac's model, no
cloud): for each, right first action, speech end → first action, and wrong targets. Skyfall needs macOS 27 (this Mac has
27.2) and its own 3.2 GB Gemma model; it is a separate app that must be installed and given Accessibility, Screen
Recording and Microphone by the user. Speak each sentence (or play it with `say`) with the page in front; time from the
end of speech to the first visible action from a screen recording, the same for both apps.

| Set | App | Right first action | Speech end → action p50 s | Wrong targets |
|---|---|---:|---:|---:|
| Everyday 40 (en) | Skyfall 0.4.0 | — | — | — |
| Everyday 40 (en) | Eye main | — | — | — |
| Practice pages 20 | Skyfall 0.4.0 | — | — | — |
| Practice pages 20 | Eye main | — | — | — |

What is known without the live run: on the 20 practice cases Eye's local lane with Qwen3.5 2B clicks 11 (all right),
hands 9 to the cloud and clicks nothing wrong (docs/eye-local-models.md, F8); with the choice judged while the user still
speaks (F10) that lane's decision is ready at the end of speech when the words and the screen are unchanged.
