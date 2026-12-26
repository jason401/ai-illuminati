# Eye of Providence

Open Eye from the menu or with ⌃Space (⌥⌘E where ⌃Space belongs to macOS or another app). A small panel opens at the top of the screen. Settings → Eye chooses a display, shortcut, brain and action limit. Speak a goal or type it and press Return. While the panel is up and Eye is on, the microphone listens unless muted (the mic button, ⌘D). A finished sentence is the goal. One said while a goal runs replaces it. "멈춰", "그만" or "stop" alone, Esc, Stop, closing or hiding the panel end the goal. The user's own mouse or keys pause a goal until they have been still for 2 seconds. A goal ends after 3 minutes, not counting those pauses.

There is no observe-only mode. Eye acts through MacControl's checks and approval cards, the same hands as the chat AI's `mac_*` tools. Every request, said or typed, is a turn with exactly one result. That holds also when Eye is off, starting, locked or has its hands off. The panel's three lines show what was heard, what Eye understood and the result.

Goal text (including transcribed commands), action results and approval events appear in a read-only Eye chat excluded from device sync. Avoid dictating secrets. No automatic audio or frame recording. The local timing log at `~/Library/Logs/AI Illuminati/eye.jsonl` keeps numbers and frame kinds only. It rotates at 2 MiB. Use `python3 tools/live_replay.py --timings "$HOME/Library/Logs/AI Illuminati/eye.jsonl"` for p95 by frame kind.

## Who decides

- **Rule steps** (`EyeIntents`): open, switch to or quit an app, a web address or search, new tab, back, reload, type, keys, scroll, a unique label, pointing at a label. They need no model. A label must name one enabled control in the Accessibility snapshot. The steps run in order through the same checks as the model's. From the first step only a model can do, the model gets the rest of the request as its goal.
- **The local model** (the default, `eye.step` role): the small model on this Mac keeps a warm memory of the screen. It gets a keyframe when much changed, else only the changed parts. While Eye is idle it updates that memory in the background. While the user still speaks it may decide speculatively (used only if the sentence and screen stay the same) and run a reversible first clause that needs no card, such as opening an app.
- **A cloud model** (Auto · fast, Auto · accurate, or one account's model, after the user agreed for that account): it sees the whole screen and up to 60 numbered controls each step and keeps no memory. One call may carry several lines of actions. Each later line runs only while the line before changed no more than it expected. After a `done` the settled screen is checked once more (twice a goal). Offline or with no such account, Auto falls back to the local model. A model the user picked stops when it cannot answer.

Before each action the chosen control is found again by label and role, and MacControl checks that the target, front app and screen did not change. Sensitive apps and risky inputs ask with a card. After the action Eye looks for the expected signal (front app, title, focus, value or screen) for up to 1.5 s.

## Code map (`app/modules/AIEye`)

| File | Part |
|---|---|
| `EyeController.swift` | the panel, ears and hot key wiring; the cloud call (`sendCloud`) |
| `EyeRun.swift` | turns, start and stop, display watching, a goal's start and end; stored state |
| `EyeLoop.swift` | the goal loop: wait for a quiet, settled screen, the next rule step or the model's answer; the local model's keyframe/changes and always-on vision |
| `EyeAct.swift` | the answer to an action or an end, the checks and card, the action, its verification, a bundle's second half, recovery |
| `EyeSettle.swift` | the user's input watch, settling, waiting for an opened app; early clauses and speculation while speaking |
| `EyeGoalState.swift`, `EyeRecovery.swift` | pure rules: limits, what the model reads next, what to retry |
| `EyeHands.swift`, `MacControl.swift`, `MacElements.swift` | the hands, shared with the chat's `mac_*` tools |
| `EyePrompt.swift`, `EyeCloudCall.swift` | the cloud prompt and its reply lines |

The plan for what comes next is `docs/EYE_SKYFALL_PLAN.md`.

## Offline replay

Use the Eye venv with an already downloaded local model folder. Prepare a private JSONL file with PNGs at display-point resolution. Each new goal resets the sequence. Use an explicit reset for a scene cut. A box is [left, top, right, bottom) in display points. Optional expected keys match the engine's parsed action. An unlabeled frame contributes timing only.

```jsonl
{"image":"before.png","goal":"Open the menu","expected":{"do":"click","box":[31,40,85,72]}}
{"image":"menu.png","note":"Menu opened","expected":{"do":"click","box":[38,104,150,130]}}
{"image":"after.png","reset":true,"expected":{"do":"done"}}
```

Run `python tools/live_replay.py session.jsonl --model /path/to/local/model`. The reference resets on every changed image. The incremental run appends a padded difference bounding box and skips identical images. Both use the same labeled frames. The optional `--thumbnail` experiment uses unanchored crops plus a low-resolution overview. This replay isolates the model from the Swift tile filter, display capture, safety checks and clicks. The gap is incremental minus full accuracy in percentage points. `changed_gap_pp` compares only frames that used a crop. Score both drag endpoints with `box` and `drop_box`. For a memory run use `python tools/eye_bench.py --image screen.png --scale 1 --soak 1800 --json report.json` in the Eye venv with a private 1× fixture. This repeats one crop, records process and MLX memory and never controls the Mac. Check the sample counts before interpreting it. Do not commit recordings.

## Device checks

Use a disposable TextEdit document and a local test page with inert controls. Decline the first approval card, then approve a separate goal. Change the front PID, field, button label or screen position during inference and during approval. Cover the target with the panel. Confirm no stale events. Exercise both display origins, sleep, lock, Esc, replacement speech, keyboard and mouse takeover, microphone mute and hiding the panel. Include idle, checkbox, menu, scroll, video and window transitions.

On the target Mac record the model, display size, 20 mixed Korean/English voice commands and recognized goals, observed proposals, confirmed app outcomes, stale clicks, and memory over 30 minutes. Targets are zero stale clicks, p95 change-to-input at most 1 s excluding approval waits, and incremental accuracy within 5 percentage points of full. Record cold keyframes separately. No device result is inferred from unit tests.
