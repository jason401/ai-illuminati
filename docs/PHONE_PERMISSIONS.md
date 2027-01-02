# iPhone permissions: "Mini" → 권한 (contract)

The phone page's top middle (this Mac's name) opens `#perm`: the same switches as the Mac's Settings (auto-approval,
What AIs can use from Settings by AI's "For all AIs", macOS permissions to look at). The App answers it (`app/macos/PhonePermissions.swift`,
wired in `PhoneAccess.handle`); the page (`AIRemote/RemotePage.swift`) only shows what the server sends.

## Who may change what
- Reading needs the chat key (`x-remote-key` / `k`) like every `/api/` call.
- Changing needs the **permission key** too: header `x-perm-key`, 64 hex characters the phone made itself, kept in the
  page's `localStorage` (`permKey`). The Mac keeps only its SHA-256, in the app's settings (`phone.permissionKey`; it
  is never in `remote.json`, and a hash opens nothing), so another Mac or an AI that read the chat key can look but not change.
- Pairing (once): the phone makes the key, sends it (`POST /api/perm/pair`), shows the 6 digits the Mac answers; the user
  types them in the Mac's iPhone window. Only the key whose digits the user typed is kept (a second pending key with the
  same digits: neither). Digits last 10 minutes; at most 3 wait at once.
- Narrowing applies at once. Widening needs `confirm: true` (the page's sheet): the server compares before and after.
- Every change, from the phone or the Mac, is one line in `~/Library/Logs/AI Illuminati/permission-changes.jsonl`
  (who, what, before → after, when; never a key). A widening anywhere sends an iPhone push that opens `#perm`.

## GET /api/perm → 200
```json
{
  "version": "3f9a0c12ab45",
  "device": "Mini",
  "paired": true,
  "canChange": true,
  "live": [{"id": "auto", "text": "자동 승인: 전부 · 바로 · 끌 때까지"}],
  "auto": {
    "on": true, "left": "끌 때까지",
    "length": -1, "lengths": [{"value": 3600, "title": "1시간"}, {"value": 7200, "title": "2시간"}, {"value": 14400, "title": "4시간"},
                              {"value": 28800, "title": "8시간"}, {"value": -1, "title": "끌 때까지"}],
    "scope": "all", "scopes": [{"value": "safe", "title": "안전한 것만"}, {"value": "all", "title": "전부"}],
    "wait": 0, "waits": [{"value": 0, "title": "바로"}, {"value": 60, "title": "1분"}, {"value": 300, "title": "5분"}],
    "recent": [{"at": "2026-12-27T05:22:00Z", "title": "샌드박스 밖 명령", "detail": "first 200 characters"}]
  },
  "choiceTitles": {"off": "끔", "ask": "묻기", "on": "켬"},
  "tools": {
    "notes": ["터미널이 꺼져 있어서 샌드박스 밖도 꺼져 있어요."],
    "rows": [{"capability": "terminal", "title": "터미널", "help": "", "choices": ["off", "on"], "value": "on", "enabled": true},
             {"capability": "chrome", "title": "Claude in Chrome", "help": "Claude만", "choices": ["off", "on"], "value": "on", "enabled": true}]
  },
  "mac": [{"id": "screen", "title": "화면 기록", "ok": true}, {"id": "accessibility", "title": "손쉬운 사용", "ok": true},
          {"id": "notifications", "title": "알림", "ok": null}]
}
```
- `live`: what runs without cards now (the menu bar's top lines); empty when nothing does.
- `auto.on` false: `left` is null; `length` is the last picked one (the ✓). `recent`: newest first, at most 8.
- `tools` (2027-01-01): one app-wide row per capability (`AICapabilities`), the same for every AI; there are no per-AI
  rows any more. A row: `choices` two (`off`, `on`) or three (`off`, `ask`, `on`); `help` says "Claude only" for Claude in
  Chrome and My Claude Code settings (the latter always off for Enterprise accounts), plus what goes to a school or work
  account when one is in the list; `enabled` false is grey (outside the sandbox with the terminal off). `notes` go under the rows.
- `mac[].ok` null: not known on this Mac. These are shown only; changing them is the Mac's System Settings.
- `canChange` false: view only (no key, or not the paired one); the page offers [이 iPhone으로 바꾸기].

## POST /api/perm (header `x-perm-key`)
Body `{"version": "<from GET>", "confirm": false, "change": {...}}`, one change:

| `change` | meaning |
|---|---|
| `{"what": "allOff"}` | auto-approval off |
| `{"what": "autoOff"}` | auto-approval off |
| `{"what": "autoLength", "value": 3600}` | on (or a new length) from now; `-1` until turned off |
| `{"what": "autoScope", "value": "safe"}` | `safe` or `all` |
| `{"what": "autoWait", "value": 60}` | `0`, `60` or `300` seconds |
| `{"what": "capability", "capability": "screen", "value": "on"}` | for all AIs: `off`, `ask` (three-choice rows), `on` |

Answers:
- 200: the new snapshot (as GET).
- 400 `{"error"}`: a bad body or a value not offered.
- 403 `{"error", "pair": true}`: no or a wrong `x-perm-key`.
- 409 `{"error", "confirm": true, "question": "자동 승인을 켤까요?", "detail": "…"}`: a widening without `confirm`; the page
  shows a sheet with `question` and `detail` ([취소] [켜기]) and sends the same body with `confirm: true`.
- 409 `{"error", "stale": true}`: `version` differs (changed on the Mac meanwhile): the page reads again.

A wider setting enables auto-approval, extends its duration, selects `all`, shortens the wait, or moves a capability from `off` to `ask` or `on`.

## POST /api/perm/pair (chat key)
Body `{"key": "<64 hex>"}` → 200 `{"code": "123456", "minutes": 10}`; 400 a bad key; 429 three already wait.
The page keeps the key (`localStorage.permKey`), shows the digits with "Mac의 iPhone 창에 이 숫자를 입력해 주세요", and
reads `GET /api/perm` with the key every 2 s until `canChange` is true.

## POST /api/perm/unpair (header `x-perm-key`)
Forgets the paired key → 200 `{"ok": true}`.

## Push
A widening sends `title` "권한이 넓어졌어요", `body` what changed, `open` `#perm`: the page opens `#perm` for that hash
(at start and on the service worker's message) like `#inbox`.

### Where the keys are (2026-12-28)

The page's key (`phone.key`) and the paired phone's SHA-256 (`phone.permissionKey`) are in the app's settings. From
2026-12-27 they sat in the Keychain behind a signed XPC service with the permission seal; that was taken out (the
user's decision) because a Keychain that could not be read stopped the phone page and every switch with no way back.
An AI's command that would write `phone.*` or a permission switch waits for the user (`AutoApproval.switches`).
A page key that the 12-27 version moved into the Keychain is not read back: the app makes a new one, so scan the new QR.
