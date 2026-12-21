# Eye of Providence

Open Eye from the menu or with ⌃Space (fallback ⌥⌘E). Settings → Eye chooses a display, shortcut, model and action limit. Turn Eye off before changing display or model. Install the Eye engine and download the model once. Enable local models and grant Screen Recording access. Speech uses on-device Korean transcription on macOS 26+ while the panel is visible and Eye is ready or working. ⌘D switches the microphone while the panel is open. Text entry works without speech.

Each launch starts in **Observe only**. Speak a goal or type it and press Return. A proposed input ends the goal without creating a MacControl session. Select **Execute** explicitly to enable input with Accessibility permission. Start in Safari, Chrome, TextEdit, Calculator or Preview. A new goal replaces the previous one. Esc, Stop and the spoken stop words end the goal. Display configuration, lock, sleep and Space changes cancel a pending goal. After capture restarts give a fresh goal. A disconnected selected display needs a new selection.

Goal text (including transcribed commands), action results and approval events appear in a read-only Eye chat excluded from device sync. Avoid dictating secrets. No automatic audio or frame recording. The local timing log at `~/Library/Logs/AI Illuminati/eye.jsonl` keeps numbers and frame kinds only. It rotates at 2 MiB. Decision latency starts at the first pending captured change or the initial request to look. Execution latency ends when input returns, subtracting time spent waiting on a card. It does not establish that an action succeeded in the target app. Use `python3 tools/live_replay.py --timings "$HOME/Library/Logs/AI Illuminati/eye.jsonl"` for p95 by frame kind.

## Offline replay

Use the Eye venv with an already downloaded local model folder. Prepare a private JSONL file with PNGs at display-point resolution. Each new goal resets the sequence. Use an explicit reset for a scene cut. A box is [left, top, right, bottom) in display points. Optional expected keys match the engine's parsed action. An unlabeled frame contributes timing only.

```jsonl
{"image":"before.png","goal":"Open the menu","expected":{"do":"click","box":[31,40,85,72]}}
{"image":"menu.png","note":"Menu opened","expected":{"do":"click","box":[38,104,150,130]}}
{"image":"after.png","reset":true,"expected":{"do":"done"}}
```

Run `python tools/live_replay.py session.jsonl --model /path/to/local/model`. The reference resets on every changed image. The incremental run appends a padded difference bounding box and skips identical images. Both use the same labeled frames. The optional `--thumbnail` experiment uses unanchored crops plus a low-resolution overview. This replay isolates the model from the Swift tile filter, display capture, safety checks and clicks. The gap is incremental minus full accuracy in percentage points. Check the sample counts before interpreting it. Do not commit recordings.

## Device checks

Use a disposable TextEdit document and a local test page with inert controls. Verify observe-only never moves the pointer, decline the first execution card, then approve a separate goal. Change the front PID, field, button label or screen position during inference and during approval. Cover the target with the panel. Confirm no stale events. Exercise both display origins, sleep, lock, Esc, replacement speech, keyboard and mouse takeover, microphone mute and hiding the panel. Include idle, checkbox, menu, scroll, video and window transitions.

For M3 Pro and M4 separately record the model, display size, 20 mixed Korean/English voice commands and recognized goals, observed proposals, confirmed app outcomes, stale clicks, and memory over 30 minutes. Targets are zero stale clicks, p95 change-to-input at most 1 s excluding approval waits, and incremental accuracy within 5 percentage points of full. Record cold keyframes separately. No device result is inferred from unit tests.
