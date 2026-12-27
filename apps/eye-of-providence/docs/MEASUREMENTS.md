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

## 2026-12-27 · real device, first part

- Approval: the card in AI Illuminati (37dc67e) was allowed at 12:14:45 with no hang; the client list is sealed again
  (`1 allowed`), Eye of Providence holds one `modelhub.sock` connection and its token is in the Keychain.
- Settings window read through Accessibility: Screen Recording, Accessibility, Microphone, Speech Recognition and
  Notifications all "Allowed"; ModelHub connected.
- An unsigned Python client on `modelhub.sock`: `unauthorized` ("Peer must be a signed application bundle") in 8 ms,
  then closed; no card, the client list unchanged.
- Found: Auto said "no personal cloud account available" although the personal Claude and ChatGPT accounts were
  there. The cause was the missing screen consent (the in-app Eye's `eyeCloudConsent` is not copied, on purpose).
  Now the panel says consent is needed and turning on asks once (`EyeController.needsConsent`).
- Found: after `--install` macOS asks for the login keychain password for "Eye of Providence permission seal". The app
  has no Team ID, so "Always Allow" is tied to the build's code hash and every rebuild asks again (AI Illuminati's
  `HANDOFF-history.md` notes the same). Answer once per install with the password and **Always Allow**.

## 2026-12-27 · after reinstall

The installed app reconnected to ModelHub. Its settings window reported Screen Recording, Accessibility,
Microphone, Speech Recognition and Notifications all allowed after replacement and Keychain confirmation.
The Mac mini had no input device at the time of the post-split check. Microphone authorization alone does
not verify speech input.

The standalone Haiku smoke run used a separate inbox. Notes completed in eight steps (16.26 s elapsed).
The other six tasks ended without authorization. The app reported either refusal or no answer within
60 seconds. Those elapsed times include the approval wait and cannot be used as inference timings.

| Task | Steps | Wall time (s) | Outcome |
|---|---:|---:|---|
| Browser | 0 | 64.00 | Click not authorized |
| Finder | 2 | 64.23 | Return not authorized |
| Settings | 0 | 61.40 | Click not authorized |
| Mail | 0 | 79.73 | Click not authorized |
| Calendar | 0 | 64.80 | Click not authorized |
| Notes | 8 | 16.26 | Passed |
| Voice chat task | 0 | 62.61 | Click not authorized |

RSS during the run (212 samples, about two seconds apart) ranged from 147.5 to 255.5 MiB,
with a median of 218.2 MiB. The earlier embedded run stopped on its first request without a reply.
There is no matched baseline for a speed comparison. Keep the approval checks enabled for a supervised rerun.

The prior app process terminated normally at 12:55:39 after the last recorded inbox heartbeat at 12:38:00.
The precise idle start was not recorded. The independent clock test checks the 15-minute threshold.

## Remaining device checks

After updating AI Illuminati, remove its microphone and speech permissions, then verify spoken input
with an audio source, protected-window behavior, chat controls with the standalone app closed, idle exit
and reconnection across a host restart. The host's isolated build and tests ran with the entire apps
directory absent. The replacement-client test uses an injected peer identity over a real Unix socket.
