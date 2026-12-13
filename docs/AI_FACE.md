# How AI Illuminati uses AI Face

AI Face (a separate menu bar app) is a local MCP server, used the way Claude desktop or Codex use it: AI Face writes its
entry into AI Illuminati's host file `mcp.json` (docs/MCP_HOST.md), as it writes Claude desktop's config, and the app runs
it like any server (2026-12). Nothing of AI Face is built into the app; its tools reach the AIs as `ai-face__<tool>` with
the rules, "Used by", Enterprise read-only limit and approval cards every server gets. The older links (FaceLink, the face
socket, the `<face>` tag, the assistant's fixed AI Face reads and tool marks) are gone; the git history keeps how they worked.

## Who decides what

- AI Face: which apps are connected (one key each), one switch per feature, the data range (rooms, accounts, calendars),
  its fixed rules (no sending, only events it made, its own confirmation and Undo). A feature that is off is not in
  `tools/list`; a change is announced with `notifications/tools/list_changed`, which the app follows. A key it does not
  accept gets a JSON-RPC error to `initialize`.
- AI Illuminati: whether a program from `mcp.json` may run (turned on once per program), per tool always allow / ask /
  block, which AIs use the server, the assistant's line and "others' writing" mark. Defaults as for every server: a tool
  marked `readOnlyHint` runs, the rest ask.

## Connecting

1. AI Face › Settings › AI › AI Illuminati › Connect writes, with a new key:

   ```json
   {"mcpServers": {"ai-face": {"command": "/usr/bin/python3", "args": ["…/AI Face/ai_face_mcp.py"],
                               "env": {"AIFACE_KEY": "…"}}}}
   ```

   into `~/Library/Application Support/AI Illuminati/mcp.json` (its other entries kept, swapped in whole, 0600).
2. AI Illuminati sees the change within moments (no restart). A program it has not run before waits switched off:
   Settings › MCP › "Added by other apps (mcp.json)" shows `ai-face` with its command, and the inbox has an item. Turning it
   on (after a question that shows the command) approves that program, and it connects.

Connect again in AI Face (a new key): only the key changes, so it stays on and restarts with the new key at once; switch,
tool rules, Used by, the assistant's settings and approved cards stay. A key in the arguments (`--key …`), or a key moved
from there to the environment, counts the same. Another command, other arguments or another variable (PATH, …: a
different program) waits for the user again and starts with the default rules.

Disconnect in AI Face (the entry gone): the server stops and leaves the list. Its approval and rules stay under the name,
so the same program connected again is on at once. The app cannot edit or remove the entry itself.

A key AI Face refuses: the row shows "Not connected · The server refused the connection: <AI Face's words>", and the app
tries again after the entry changes (a new Connect), the switch, Reconnect or 10 minutes, not every 30 seconds.

Pasting the entry into Settings › MCP › Add Server… still works (it is then the user's own server in `mcp-servers.json`,
and wins over `mcp.json`'s of the same name), but AI Face's Connect is the way: AI Face then sees the connection and keeps
the key up to date.

Codex runs switch off every MCP server in the account's `config.toml` (`CodexMCP.off`), as Claude runs use
`--strict-mcp-config`: AI Face's entries in Codex or Claude Code do not reach the app's runs; tools reach a model only
through the app's gateway.

## Tool names the app knows

Only the one-time update code below names AI Face's tools. Everything else treats `ai-face` as any server.

## The 2026-12 update (once per Mac)

Before, the app's own link (FaceLink) ran `mcp.json`'s `ai-face` (written by AI Face's old Illuminati button, with
`AIFACE_AGENT` and no key). `ExternalMCP.keepRunningServers()` runs once at start:

- If that link ran it (an executable at an absolute path, its first argument a file in `~/Library/Application Support/AI
  Face`, and `ai-face` not switched off): that program is approved, and the six face tools (`set_expression`,
  `get_expression`, `start_timer`, `cancel_timer`, `show_photo`, `show_clock`) are saved as always allowed unless the user
  set a rule (they ran on every reply before). Nothing to click: when AI Face starts it puts its key in (its status was
  "other", so it connects again), which changes no approval.
- Any other `mcp.json` entry waits switched off like a new one.
- The assistant's old AI Face sources, routine tools, "@app" solo rules and grants moved to the name `ai-face` earlier
  (AssistantApp `moveFace`).

Ship AI Illuminati and AI Face to stable on the same day. If only AI Face is new, the old app's link sends no key and AI
Face refuses it once every connection uses keys; if only AI Illuminati is new, the old AI Face's entry runs without a key.
