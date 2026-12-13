# AI Illuminati ↔ AI Face

AI Face (a separate menu bar app) is an outside MCP server for AI Illuminati, the same as for Claude desktop: nothing of
it is built into the app (2026-12). Its tools reach the AIs as `ai-face__<tool>` with the rules, "Used by", Enterprise
read-only limit and approval cards every server gets (Settings → MCP). The older link (FaceLink, the face socket, the
`<face>` tag, the assistant's fixed AI Face reads and tool marks) is gone; the git history keeps how it worked.

## Who decides what

- AI Face: which apps are connected (one key each), one switch per feature, the data range (rooms, accounts, calendars),
  its fixed rules (no sending, only events it made, its own confirmation and Undo). A feature that is off is not in
  `tools/list`; a change is announced with `notifications/tools/list_changed`, which the app follows.
- AI Illuminati: per tool always allow / ask / block, which AIs use the server, the assistant's line and "others'
  writing" mark. Defaults as for every server: a tool marked `readOnlyHint` runs, the rest ask.

## How it connects

AI Face's Connect writes its entry into AI Illuminati's `mcp.json` (`~/Library/Application Support/AI Illuminati/`) in
Claude desktop's shape and removes it on Disconnect:

```json
{"mcpServers": {"ai-face": {"command": "/usr/bin/python3", "args": ["…/ai_face_mcp.py"],
                            "env": {"AIFACE_AGENT": "illuminati", "AIFACE_KEY": "…"}}}}
```

The app only reads that file (ExternalMCP `readShared`): it is never copied into `mcp-servers.json` (the app's own file)
and never written. Any server in it is a plain server, whatever its name:

- New, or its command or arguments changed: listed switched off ("Added by other apps") until the user turns it on.
  Turning it on approves exactly that command; a changed one also loses its rules (another program under the same name
  inherits nothing). Only the environment (a new key after Disconnect and Connect) changing keeps it on.
- A name the user's own servers already have: theirs is used, the mcp.json one is shown as not used.
- Removed from the file: gone from the list.
- The app was running AI Face before this change: that `ai-face` entry is approved once at the update
  (`ExternalMCP.keepRunningServers`), so it stays on.
- Claude desktop import skips names that mcp.json already has (AI Face writes there too, with another key).
- Codex runs switch off every MCP server in the account's `config.toml` (`CodexMCP.off`), as Claude runs use
  `--strict-mcp-config`: tools reach a model only through the app's gateway.

## What AI Face should change

1. Pass the key in `env` `AIFACE_KEY` only, like its Claude desktop entry (it shows in `ps` as an argument). Keep
   `--key` in `args` until no AI Illuminati older than this change is left on the user's Macs (two of them): an argument
   change makes the app ask once more.
2. A refused key (Disconnect): answer `initialize` and `tools/list` with a JSON-RPC error, not an empty list, so the app
   shows the server's own message as the failure instead of "connected, 0 tools".
3. Write `mcp.json` whole (temporary file, then rename) with mode 0600.
4. Optional: put "call set_expression with the tone of each reply" in the MCP `initialize` `instructions`; the app does not
   pass server instructions to models yet.

Order: AI Illuminati first (stable), then AI Face 1–3, and `--key` out last.
