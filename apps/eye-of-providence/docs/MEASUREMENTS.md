# Measurements and checks (Phase 3 of the split)

## 2026-12-27 · before the real-device run (Mac mini M4)

Measured with `tools/interop/run.sh`: this app's `ModelHubClient` against AI Illuminati's real `ModelHubServer`
(AIRuntime from the same checkout), with stub peer check, accounts and model backends, so the numbers are the socket,
framing, JSON and image hand-off cost only, not a model's time.

| Round trip | n | median | p95 | max |
|---|---|---|---|---|
| `status` | 300 | 0.13 ms | 0.36–0.47 ms | 0.47–0.75 ms |
| `screen.session.keyframe`, 300 KB PNG by 0600 file | 60 | 0.20–0.22 ms | 0.57–0.72 ms | |
| `infer.run` streamed, one 300 KB image | 60 | 0.35–0.36 ms | 0.43–0.86 ms | |

Target was p95 ≤ 5 ms: met by about ten times.

Same run, every endpoint round trip (27 checks): hello with token issue, saved token on reconnect, status, models.list
(school account left out), models.refresh, models.pick, school account refused on `infer.run`, infer.warm, streamed
`infer.run` (chunks and events), temp images deleted after the call, cancel mid-stream (0.45 s), infer.dropCaller,
screen.session start (progress) / keyframe / delta / decide / checkpoint / restore / score / reset / stop, unknown op,
server restart → drop seen → reconnect with the saved token.

`tools/interop/peer.sh`, AI Illuminati's real `KernelPeerVerifier`:
- an app bundle signed like this one (hardened runtime, "AI Illuminati Local Signing") passes: bundle ID and leaf
  certificate hash reach the approval step;
- a plain compiled binary (linker signature only) is refused: "Ad-hoc signed peers are not allowed";
- a binary with its signature removed does not run at all on Apple silicon.

`tools/interop/server_check.sh`, the other direction (this app's `SignedIlluminatiServer`, checked before `hello` so
no token or picture reaches an impostor): with the client signed like this app, a server signed like AI Illuminati
(`local.aiilluminati`, same certificate, without hardened runtime as `build_app.sh` signs it) connects; the same
certificate under another bundle ID and a plain compiled binary are refused.

Installed app (`tools/build.sh --install`, twice: first install and replace; no backup or staging copy left; the
designated requirement and the microphone entitlement on the installed bundle), opened in the background for 8 s while
AI Illuminati had no `modelhub.sock` yet (the installed AI Illuminati predates the API): no crash, idle RSS 65 MB,
0 % CPU; the first start copied only non-sensitive settings (`eyeMigrated`, no `eyeBenchInbox`, no `eyeHandsFull`).

## Still to do on the real device (needs the user)

1. Update AI Illuminati (beta channel) so it has the ModelHub API, open `/Applications/Eye of Providence.app`, allow the
   card in AI Illuminati.
2. System Settings: Screen Recording, Accessibility, Microphone, Speech Recognition for Eye of Providence.
3. Then: rebuild + `--install` keeps the four permissions; a goal end to end; bench smoke (`Bench/eye_tasks/run.py
   --smoke`) against the in-app Eye's earlier numbers; idle and working memory (RSS); 15 idle minutes quit; AI
   Illuminati quit → "not running" → reopen → reconnect.
