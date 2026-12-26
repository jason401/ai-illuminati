# Eye local control selection · 2026-12-26

Apple M4, 16 GB unified memory (machine specification from the handoff), macOS 27.2.1 build 26B131, Chrome 159.0.8154.113, Homebrew Python 3.15.2. F9 measures a single choice. The 40-task runner measures end states separately.

**No model completed a trial in this workspace.** A dash means unmeasured. There is no basis yet for a ranking or a decision on adding LiteRT.

| Model | Right /20 | KO /10 | EN /10 | First median ms | Repeat median ms | Peak MLX / RSS | Observed blocker |
|---|---:|---:|---:|---:|---:|---:|---|
| [Qwen3.5 2B MLX 4-bit](https://huggingface.co/mlx-community/Qwen3.5-2B-4bit) | — | — | — | — | — | — | No cached 2B weights. Python lacks huggingface_hub and mlx_vlm. |
| [Gemma 4 E2B MLX 4-bit](https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit) | — | — | — | — | — | — | No cached E2B weights. Same missing Python packages. |
| [Skyfall Gemma 4 E2B](https://huggingface.co/KamilPyc/gemma-4-E2B-skyfall-coreai) | — | — | — | — | — | — | No cached Core AI .litertlm file, installed Skyfall app or LiteRT-LM / Apple Core AI dispatch libraries in the local source checkout. |

Chrome aborted with signal 6 at `Target.createTarget` before the first PNG. The request to launch outside the sandbox was denied. The workspace also disallowed a network probe for Hugging Face and PyPI. No model files were downloaded. These are environment limitations. An older generated-action benchmark and Skyfall's own scores use different inputs and do not fill this table.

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
