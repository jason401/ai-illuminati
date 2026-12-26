# Eye local control selection · 2026-12-26

Apple M4, 16 GB unified memory (sysctl), macOS 27.2.1 build 26B131, Chrome 159.0.8154.113, Homebrew Python 3.15.2. F9 measures a single choice. The 40-task runner measures end states separately.

Measured on this Mac on 2026-12-26 (Claude (개인), main after b33696a), in a throwaway MLX-VLM 0.8.5 environment at
`~/Library/Caches/eye-bench/venv` (outside the app's folders), the 20 cases rendered by headless Chrome from the practice pages.

| Model | Right /20 | KO /10 | EN /10 | First median ms | Repeat median ms | Peak MLX / RSS | Notes |
|---|---:|---:|---:|---:|---:|---:|---|
| [Qwen3.5 2B MLX 4-bit](https://huggingface.co/mlx-community/Qwen3.5-2B-4bit) `674aaa7` | 15 | 7 | 8 | 3224 | 49 | 2.71 GB / 1.30 GB | the app's own Python session (engine.py); wrong: popup en (C for none), repo ko (D for none), rows ko (a for X), search ko (B for A), settings en (E for C); repeats changed 0 |
| [Gemma 4 E2B MLX 4-bit](https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit) `2387675` | 18 | 9 | 9 | 693 | 27 | 4.30 GB / 1.40 GB | MLX-VLM's Gemma 4 with its own template and cache (not yet the app's engine); wrong: popup en (C for none), repo ko (B for none); repeats changed 0 |
| [Skyfall Gemma 4 E2B](https://huggingface.co/KamilPyc/gemma-4-E2B-skyfall-coreai) | — | — | — | — | — | — | not run: a LiteRT-LM `.litertlm` model needs the LiteRT-LM runtime and Apple Core AI dispatch libraries, which neither the app nor this harness has; adding LiteRT is not needed while Gemma 4 E2B on MLX already reaches 18/20 |

"First" is one case's image load, screen-and-labels prefill and scoring; "repeat" scores the same request again on the cached
screen (the app's same-screen prefix reuse, F7). Model load, rendering and downloads are excluded. Peak MLX and RSS overlap.

What it means for Eye:
- Gemma 4 E2B meets the plan's local choice bar (18/20) and is about 4.6× faster on a new screen than Qwen3.5 2B; it uses
  about 1.6 GB more MLX memory at peak. Using it as Eye's model needs mlx_eye's engine to load Gemma 4 (today it loads the
  Qwen3.5 family); that is a follow-up, and which model Eye uses stays the user's choice in the models window.
- Qwen3.5 2B (15/20) through the app's own session is what Eye's local lane gets now. EyeChoice acts only on a share of 0.8
  or more that also survives the shuffled list, so a wrong top pick more often goes on to the cloud than gets clicked.
- 20 cases are few: one case is 5 points. Treat the gap between the two models as real, the exact scores as rough.

## F8: Eye's own local lane on the same 20 cases (2026-12-26)

The 20 cases again, but asked the way Eye's local lane asks (`EyeChoice.decide` in AIEye/EyeRouter.swift, mirrored by
`tools/bench/eye_choice/rescore.py`): first Kamil's eight lanes (click must be the top lane with at least the lane share),
then the controls as letters plus "none" (the pick needs a share of 0.8), then the same question with the list shuffled
(the pick must not change). What the lane does not pick goes on to the cloud (or the local agent). Qwen3.5 2B MLX 4-bit
`674aaa7` through the app's own engine (mlx_eye `Session`, same-screen prefix reused); the screen is loaded before the
timer, so the time is the request's three questions on a held screen.

| Lane share | Clicked | Right | Wrong | Handed on | "None" cases handed on | Median ms |
|---:|---:|---:|---:|---:|---:|---:|
| 0.8 (first version) | 6 | 6 | 0 | 14 | 2/2 | 337 |
| **0.5 (now, `EyeChoice.laneShare`)** | **11** | **11** | **0** | 9 | 2/2 | 437 |
| 0 (click only has to be the top lane) | 12 | 12 | 0 | 8 | 2/2 | 488 |

- No wrong click at any lane share: the pick's 0.8 and the shuffled recheck keep the wrong top picks of the plain
  comparison above (Qwen 15/20 when it must always answer) from being clicked. Those go to the cloud instead.
- 0.8 on the lane question was the main loss (8 of the 14 handed on). 0.5 is the middle: it doubles what the Mac
  answers by itself and keeps "click" the clear first lane. 20 cases are few; the count of wrong clicks is what to watch
  in real use (eye.jsonl route `local`, EyeTrace).
- The plan's bar (18/20 first actions right) is not met by the lane alone with this model: 11 right, 9 handed on, 0 wrong.
  Gemma 4 E2B (18/20 in the plain comparison) would need mlx_eye's engine to load Gemma 4 first.
- Everyday 40 (`tools/tests/eye_intent.swift`): 29 sentences are rules, 6 go to this lane, 5 to the cloud. The 6 lane
  sentences need a live screen, so how many of them the lane finishes is measured only in real use.

```sh
M=$(ls -d ~/.cache/huggingface/hub/models--mlx-community--Qwen3.5-2B-4bit/snapshots/*/)
~/Library/Caches/eye-bench/venv/bin/python -B tools/bench/eye_choice/rescore.py ~/Library/Caches/eye-bench/cases "$M" 0.5
```

## Reproduction

Run from the repository root. The first commands check the same local prerequisites and run the render and cache-only paths attempted here. Use a fresh directory on each run. The Chrome profile is temporary.

```sh
sw_vers
python3 -V
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --version
python3 -B tools/bench/eye_models.py probe
find /tmp/skyfall-src/pyc -name liblitert-lm.dylib -o -name libLiteRtDispatch_AppleCoreAI.dylib
ls -ld /Applications/Skyfall.app /tmp/skyfall-src/pyc/.venv-litert
cases=$(mktemp -d tools/bench/eye_choice/run.XXXXXX)
python3 -B tools/bench/eye_models.py render "$cases"
python3 -B tools/bench/eye_models.py qwen "$cases"
python3 -B tools/bench/eye_models.py gemma "$cases"
```

After a successful render, in an MLX-VLM environment with both model families available, the following commands allow missing weights to download through the normal Hugging Face cache. Each command loads only one model and prints its resolved revision, per-case predictions and aggregate JSON. These live model paths remain unverified.

```sh
python3 -B tools/bench/eye_models.py qwen "$cases" --download
python3 -B tools/bench/eye_models.py gemma "$cases" --download
```

## Measurement method

- [Twenty fixed requests](../tools/bench/eye_choice/questions.json) cover ten practice pages, one English and one Korean request per page. Two requests have no match. Chrome captures 1280 × 900 PNGs with reset state. The builder exposes all invoice hover buttons equally, waits for the cookie overlay and includes enabled controls whose centers pass hit testing. It derives labels in DOM order and resolves each target selector against that same list. A missing or ambiguous target fails the build.
- IDs run A–Z then a–z, reserving n for `none` (none of these). Only the screenshot, instructions, labeled choices and request enter the prompt. The answer key remains outside it. Rank by continuation log probability with no generation. Report first-pass top-1, language splits and changed predictions on repeat.
- Per problem, the first timer includes image loading, the screen and labels prefill, and scoring. The repeat immediately scores the same request on the cached screen. Both exclude model load, Chrome rendering and downloads. Report medians over 20 pairs, process-lifetime MLX peak and macOS peak RSS in bytes. These memory figures overlap and must not be summed.
- Qwen uses the app's Python session. Gemma uses its [MLX-VLM model](https://github.com/Blaizzy/mlx-vlm/blob/main/mlx_vlm/models/gemma4/gemma4.py) and its own chat template and cache. The [Skyfall reference implementation](https://github.com/PycKamil/skyfall/blob/04da3e6/swift/Sources/SkyfallCore/Model.swift#L775-L845) scores text IDs against an element list using a cloned LiteRT session. Only its prerequisites were checked here. There is no LiteRT adapter in the app or this harness.
