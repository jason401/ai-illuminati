# Eye of Providence

Open Eye from the menu or with ⌃Space (⌥⌘E where ⌃Space belongs to macOS or another app). A small panel opens at the top of the screen. Settings → Eye chooses a display, shortcut, brain and action limit. Speak a goal or type it and press Return. While the panel is up and Eye is on, the microphone listens unless muted (the mic button, ⌘D). A finished sentence is the goal. One said while a goal runs replaces it. "멈춰", "그만" or "stop" alone, Esc, Stop, closing or hiding the panel end the goal. The user's own mouse or keys pause a goal until they have been still for 2 seconds. A goal ends after 3 minutes, not counting those pauses.

There is no observe-only mode. Eye acts through MacControl's checks and approval cards, the same hands as the chat AI's `mac_*` tools. Every request, said or typed, is a turn with exactly one result. That holds also when Eye is off, starting, locked or has its hands off. The panel's three lines show what was heard, what Eye understood and the result.

Goal text (including transcribed commands), action results and approval events appear in a read-only Eye chat excluded from device sync. Avoid dictating secrets. No automatic audio or frame recording. The local timing log at `~/Library/Logs/AI Illuminati/eye.jsonl` keeps numbers and frame kinds only. It rotates at 2 MiB. Use `python3 tools/live_replay.py --timings "$HOME/Library/Logs/AI Illuminati/eye.jsonl"` for p95 by frame kind.

## Who decides

- **Rule steps** (`EyeIntents`): open, switch to or quit an app, a web address or search, new tab, back, reload, type, keys, scroll, a unique label, pointing at a label. They need no model. A label must name one enabled control in the Accessibility snapshot. The steps run in order through the same checks as the model's. From the first step only a model can do, the model gets the rest of the request as its goal.
- **The local model** (the default, `eye.step` role): the small model on this Mac keeps a warm memory of the screen. It gets a keyframe when much changed, else only the changed parts. While Eye is idle it updates that memory in the background. While the user still speaks it may decide speculatively (used only if the sentence and screen stay the same) and run a reversible first clause that needs no card, such as opening an app.
- **A cloud model** (Auto · fast, Auto · accurate, or one account's model, after the user agreed for that account): it sees the whole screen — or the front window cropped with a 24 pt margin when cropping makes the target at least 1.25× larger after scaling to 1280 pt (V5, with view-change notices and coordinate translation) — and up to 60 numbered controls per batch ordered by request words (`+10` exact word, `+6` synonym, `+3` stem, `+2` text field, on-screen first; V4) with up to 3 overflow batches offered when the model replies `more_marks`/`none`. Eye's own panel, pill and overlay windows are left out of what Eye captures (ScreenCaptureKit excludes this app, else each of its windows: `EyeScreen.exclusionPlan`; V7). In each look, AX mark collection runs concurrently with settling and screen capture (V3). One call may carry several lines of actions. Each later line runs only while the line before changed no more than it expected. After a `done` the settled screen is checked once more (twice a goal). Offline or with no such account, Auto falls back to the local model. A model the user picked stops when it cannot answer.

Before each action the chosen control is found again by label and role, and MacControl checks that the target, front app and screen did not change. Sensitive apps and risky inputs ask with a card. After the action Eye looks for the expected signal (front app, title, focus, value or screen) for up to 1.5 s. Settling before the next look (H11) watches six front-app AX notifications (`AXValueChanged`, `AXFocusedUIElementChanged`, `AXLayoutChanged`, `AXCreated`, `AXUIElementDestroyed`, `AXTitleChanged`) together with screen changes: after the first notification it waits for 80 ms of quiet (capped at 600 ms after the first notification), and falls back to screen-change quietness up to 1.5 s when no AX notifications arrive.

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
| `EyeBenchInbox.swift` | automated bench inbox (`eyeBenchInbox`): watches even while Eye is off, writes `ready.json` every 1 s, auto-turns Eye on, per-request `model` override |

The plan for what comes next is `docs/EYE_SKYFALL_PLAN.md`.

## Bench inbox (`eyeBenchInbox`)

When `defaults write local.aiilluminati eyeBenchInbox <folder>` names a real directory owned by the user that nobody else may write (`0700`, not a symlink), `EyeBenchInbox` watches it even while Eye is off. Nothing runs and no files are written when the setting is absent.

- **`ready.json`**: rewritten atomically (`0600`) every 1 s and on state transitions: `{"at": ISO8601, "eye": "on"|"off"|"loading"|"failed", "state": text, "model": step model or null, "why": failure reason or null, "busy": bool}`. `tools/bench/eye_tasks/run.py` reads `ready.json` to fail within ~10 s when Eye is not watching or cannot start, instead of waiting out `--timeout` + `--grace`.
- **Auto-on**: when `request.json` arrives while Eye is off (or `.failed`), Eye turns on without showing modal setup alerts and runs the request once ready. If Eye enters `.failed`, `EyeBenchInbox` writes `result.json` with `status: "failed"` and the reason at once.
- **Per-request `model`**: `request.json` accepts an optional `"model"` string (`haiku`, `sonnet`, `terra`, or a full model id offered in Eye's menu; passed via `run.py --model`). It overrides only that task's step model without modifying `models.json` (`eye.step`). Models without `EyeConsent` or that cannot answer are rejected at once (`result.json` `status: "failed"` with `error`). `result.json`'s `model` always records the model actually used.

## Look and wait measurements (H11, V3, V4)

### H11 — Scripted settle wait p50 (ms)

Measured by `testEyeLook` (`tools/tests/eye_look.swift`) over 5 scripted timings per page behaviour (10 ms decision tick for H11 vs old `settle(longer: true)` 30 ms poll / 80 ms quiet / 1.5 s cap and old `waitForFront` 50 ms poll / 300 ms quiet / 1.5 s cap):

| Scripted page behaviour | Old `settle(longer:)` p50 | Old `waitForFront` p50 | New H11 p50 |
|---|---:|---:|---:|
| Instant (AX at 10–30 ms, screen at 15–35 ms) | 120 ms | 350 ms | **110 ms** |
| 300 ms animation (events until 280–320 ms) | 390 ms | 600 ms | **380 ms** |
| No AX notifications (screen changes until 160–240 ms) | 270 ms | 500 ms | **270 ms** |
| Never quiet (continuous AX every 40 ms + screen every 50 ms) | 1500 ms | 1500 ms | **620 ms** |

### V3 — Concurrent look with fake delays

Measured by `testEyeLook` via `EyeRun.concurrentLook` with fake stage delays `settle = 120 ms`, `capture = 70 ms`, `marks = 150 ms`:

| Metric | Serial sum | Theoretical max | Measured concurrent |
|---|---:|---:|---:|
| Total look wall time | 340 ms | 150 ms | **151 ms** |
| Per-stage `EyeTiming` fields | — | — | `settleMS = 124`, `captureMS = 74`, `marksMS = 151` |

### V4 — Request-word mark ranking inclusion rate

Measured on all 20 cases in `tools/bench/eye_choice/questions.json` (rendered from `tools/bench/eye_pages/*.html`; 18 cases have a target control, 2 have `target: null`, page sizes 3–32 controls). "Before (DOM)" is raw DOM/walk order; "Before (old)" is the previous `EyeMarks.select` scorer; "After (V4)" is Kamil-style `+10` exact / `+6` synonym / `+3` stem / `+2` text-field / on-screen-first ranking (strictly general UI synonyms).

| Cut | Raw pages (n = 3–32): DOM | Raw pages: old | Raw pages: **V4** | Dense (+80 toolbar distractors): DOM | Dense: old | Dense: **V4** |
|---|---:|---:|---:|---:|---:|---:|
| Top 1 | 2/18 (11%) | 6/18 (33%) | **10/18 (56%)** | 0/18 (0%) | 6/18 (33%) | **10/18 (56%)** |
| Top 3 | 10/18 (56%) | 11/18 (61%) | **13/18 (72%)** | 0/18 (0%) | 7/18 (39%) | **12/18 (67%)** |
| Top 10 | 17/18 (94%) | 17/18 (94%) | **18/18 (100%)** | 0/18 (0%) | 7/18 (39%) | **12/18 (67%)** |
| Top 20 | 17/18 (94%) | 18/18 (100%) | **18/18 (100%)** | 0/18 (0%) | 8/18 (44%) | **12/18 (67%)** |
| Top 60 (batch 1) | 18/18 (100%) | 18/18 (100%) | **18/18 (100%)** | 0/18 (0%) | 8/18 (44%) | **12/18 (67%)** |
| Batches 1–4 (≤ 240 marks) | — | — | **18/18 (100%)** | — | — | **18/18 (100%)** |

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
