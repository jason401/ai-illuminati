# Eye of Providence (The Eye)

Independent macOS menu-bar app: you say or type a goal, it looks at the screen and works the Mac (mouse, keyboard,
menus, windows) until the goal is done. It lives in AI Illuminati's repository but is its own app: its own sources,
build, signature, settings, Keychain items, permissions and tests.

- Bundle ID `local.aiilluminati.eyeofprovidence`, name `Eye of Providence` (short `The Eye`), installed at
  `/Applications/Eye of Providence.app`. Off by default: it starts only when you open it, and quits by itself after
  15 idle minutes (Settings: 5 / 15 / 30 / 60 minutes / never; a bench inbox pauses it).
- Models: only through AI Illuminati's generic local ModelHub API v1
  (`~/Library/Application Support/AI Illuminati/modelhub.sock`, NDJSON over `AF_UNIX`). The first connection shows an
  approval card in AI Illuminati; the token it issues stays in this app's Keychain item. When AI Illuminati is not
  running the panel says so and reconnects when it comes back.
- Independence: nothing here imports or reads AI Illuminati's `app/` or `tools/` at build or test time, and AI Illuminati
  never names this folder. Deleting `apps/eye-of-providence/` changes nothing in AI Illuminati.

## Layout

| Folder | What |
|---|---|
| `Sources/App/` | `main.swift` (the only caller of `EyeStore.useRealHome()`), menu-bar icon, 400pt hover panel, settings window, approval card, permission cards, auto-quit |
| `Sources/Core/` | goal loop (`EyeController`, `EyeLoop`, `EyeRun`, `EyeAct`, `EyeSettle`), intents, router, prompts, recovery, history (`EyeHistoryStore`), bench inbox, trace |
| `Sources/Voice/` | on-device transcription, spoken replies, echo guard |
| `Sources/ScreenAndHands/` | capture, marks, overlay, hands rules and this app's own copy of the Mac control code (`Mac*.swift`) |
| `Sources/ModelHubClient/` | `modelhub.sock` client (`ModelHubClient`), wire types, `RemoteScreenBrain` (local screen model sessions) |
| `Sources/Security/` | `EyeStore` (paths, settings), `EyeSealedSettings` (Keychain seal `Eye of Providence permission seal`), `L()` |
| `Resources/` | `eye_keymap.json` |
| `Tests/` | Swift tests (`main.swift` runs them) and `test_eye_bench.py` |
| `Bench/` | practice pages, 40 tasks, judges, replay and model tools |
| `tools/` | `build.sh`, `test.sh`, `make_icon.swift`; `interop/` optional checks against AI Illuminati's real server code |

## Commands (from the repository root)

- Tests: `zsh apps/eye-of-providence/tools/test.sh` (throwaway home in `mktemp -d`; never the real settings, Keychain,
  AI Illuminati or its data).
- Build: `zsh apps/eye-of-providence/tools/build.sh --stage` builds and signs `apps/eye-of-providence/build/Eye of
  Providence.app` (hardened runtime, microphone entitlement, the "AI Illuminati Local Signing" identity and a pinned
  designated requirement so macOS keeps the app's permissions across rebuilds). `--install` replaces
  `/Applications/Eye of Providence.app` (quits a running copy first).

## Data

- Settings: UserDefaults domain `local.aiilluminati.eyeofprovidence`. On first start it copies, read only and once, the
  non-sensitive Eye settings of the old in-app Eye from `local.aiilluminati` (language, speed, sounds, overlay colors,
  shortcut, action limit, instructions); permission switches and the bench folder are never copied (hands start at
  "ask for risky actions"; a bench folder is named to this app by hand).
- History `~/Library/Application Support/Eye of Providence/history.jsonl`, logs and traces
  `~/Library/Logs/Eye of Providence/`.

## Safety

- It talks only to AI Illuminati: before `hello` it checks, with the kernel's audit token of the socket's other end, a valid
  signature, bundle `local.aiilluminati` and the same certificate this app is signed with; anything else gets no token
  and no picture.
- Its hands never click AI Illuminati's windows or its own, and System Settings always needs a card, also with full access.
- Password-manager apps, sending, deleting, paying and quitting ask first (see `MacControl.verdict`).
- The permission switches are sealed in the Keychain: a value changed outside the app reads as off, and a new seal
  (first start, or the Keychain item gone) starts from the safe defaults instead of trusting what is there.

## Bench

`Bench/eye_tasks/run.py` drives the installed app through a bench inbox
(`defaults write local.aiilluminati.eyeofprovidence eyeBenchInbox <empty folder>`, delete the key afterwards). The
local-model research scripts (`Bench/eye_models.py`, `Bench/eye_choice/rescore.py`) load the `mlx_eye` engine that
AI Illuminati's ModelHub owns, from the repository's `app/resources` or `ILLUMINATI_RESOURCES`.
