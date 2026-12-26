# Eye replay against a real subscription (M4) and the thinking/effort A/B (B4)

`tools/bench/eye_replay.py` sends steps again to a real `claude` with two or more variants side by side. It is a
separate command, never part of `run_mode2`. It takes only a personal account (as Eye does), reads `accounts.json`
without writing it (hash checked before and after), copies the files it is given into a throwaway 0700 folder, and keeps
no reply text: the first action and mark, times and token counts.

- `--trace <EyeTrace file>`: a step Eye recorded (only after `defaults write local.aiilluminati eyeTraceEnabled -bool
  true`; see `docs/eye-baseline.md`). The step's own prompt and screen are sent again; a variant is right when its first
  action is the one Eye ran. `--list` shows the recorded steps.
- `--cases <rendered practice cases>`: the 20 cases of `tools/bench/eye_choice` (rendered by
  `tools/bench/eye_models.py render`), with Eye's cloud prompt read from `EyePrompt.swift` at run time (so the bench
  cannot drift from what Eye sends) and the case's controls as numbered marks; right = clicks the case's answer, or
  does not click for the two "none" cases.

## B4: Haiku's thinking and effort (2026-12-26, this Mac, Claude Code 2.1.300, personal account)

Same flags as Eye's screen call; each run interleaves the variants per case.

| Run | Variant | Right | Errors | First token p50 s | Result p50 s | API p50 s | Output tokens p50 |
|---|---|---:|---:|---:|---:|---:|---:|
| 1 | `haiku`, effort low (Eye now) | 17/20 | 0 | 0.74 | 0.78 | 0.47 | 16 |
| 1 | `haiku`, effort low, `MAX_THINKING_TOKENS=0` | 17/20 | 0 | 0.79 | 0.84 | 0.53 | 16 |
| 2 | `haiku`, effort low | 17/20 | 0 | 0.76 | 0.80 | 0.53 | 16 |
| 2 | `haiku`, effort medium | 19/20 | 0 | 1.01 | 1.04 | 0.66 | 28 |
| 3 (×2) | `haiku`, effort low | 37/40 | 0 | 0.78 | 0.80 | 0.53 | 16 |
| 3 (×2) | `haiku`, effort medium | 38/40 | 0 | 0.75 | 0.83 | 0.52 | 16 |

- **Thinking:** at effort low this Haiku writes 16 output tokens, the answer alone: there is no thinking to turn off
  (the 230-320 tokens of the 12-22 CLI bench are gone with this CLI). Turning it off changes nothing.
- **Effort:** run 2's 19 vs 17 did not hold: with both variants twice (run 3) it is 38 vs 37 of 40 at the same speed.
  No reason to change Eye's effort. The miss both share is `settings-en` (mark 4 for the right control); low alone
  answered `point` instead of a click on `form-ko` twice (runs 2 and 3) and clicked a control on the `repo-ko` "none"
  case once.
- One whole call of the practice screen (1280×900, 3-32 controls) takes about 0.8 s to the result from a cold start.
- 20 cases are few; the replay of real recorded steps (`--trace`) is the check that matters for Eye's own screens.

```sh
python3 -B tools/bench/eye_replay.py --account <personal Claude id> --cases ~/Library/Caches/eye-bench/cases \
    --variant now=haiku:low --variant nothink=haiku:low:0
python3 -B tools/bench/eye_replay.py --account <personal Claude id> --cases ~/Library/Caches/eye-bench/cases \
    --variant low=haiku:low --variant medium=haiku:medium --repeat 2
```
