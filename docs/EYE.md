# Eye of Providence

[Eye of Providence](../apps/eye-of-providence/README.md) is a separately signed macOS menu-bar app.
Open it separately and grant it Screen Recording, Accessibility, Microphone and Speech Recognition.
Its panel, voice input, action approvals, cloud consent and history belong to that app.
The first model connection asks for approval in AI Illuminati. Revoke it in the external app settings.
See the [local ModelHub protocol](MODEL_HUB_API.md).

AI Illuminati no longer starts a screen assistant or requests microphone or speech recognition access.
After upgrading, you can turn off those two permissions for AI Illuminati. Keep Screen Recording and
Accessibility for chat Mac tools. The per-account switches still control what each chat can do.
Earlier local history stays read-only and excluded from sync and memory.

## Separate builds

The main build and tests use only the host sources. Chat calls go through `AIMacControl`.
`AIRuntime` owns model calls, screen model validation and the local `mlx_eye` engine.
The screen assistant has its own copy of the input code and keeps its own settings.
Its independent tests run with `zsh apps/eye-of-providence/tools/test.sh`.

To check the boundary, use a temporary copy without the entire `apps/` directory.
Run `zsh tools/check_modules.sh`, `zsh tools/tests/run_mode2.sh` and
`zsh tools/build_app.sh --stage` unchanged. The host suite exercises chat controls
and the socket with a replacement client's identity. A new client needs user approval.

## Historical benchmarks

The following measurements predate the split. See the [standalone measurements](../apps/eye-of-providence/docs/MEASUREMENTS.md)
for the separate app.

## Look and wait measurements (H11, V3, V4)

### H11 — Scripted settle wait p50 (ms)

Measured by `testEyeLook` (`apps/eye-of-providence/Tests/eye_look.swift`) over 5 scripted timings per page behaviour (10 ms decision tick for H11 vs old `settle(longer: true)` 30 ms poll / 80 ms quiet / 1.5 s cap and old `waitForFront` 50 ms poll / 300 ms quiet / 1.5 s cap):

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

Measured on all 20 cases in `apps/eye-of-providence/Bench/eye_choice/questions.json` (rendered from `apps/eye-of-providence/Bench/eye_pages/*.html`; 18 cases have a target control, 2 have `target: null`, page sizes 3–32 controls). "Before (DOM)" is raw DOM/walk order; "Before (old)" is the previous `EyeMarks.select` scorer; "After (V4)" is Kamil-style `+10` exact / `+6` synonym / `+3` stem / `+2` text-field / on-screen-first ranking (strictly general UI synonyms).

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
