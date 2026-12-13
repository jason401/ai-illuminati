# How AI Illuminati uses AI Face

AI Face (a separate menu bar app) is a local MCP server, used the way Notion or Google Drive are: AI Face does not know
AI Illuminati, and nothing of it is built into the app (2026-12). The user adds it in Settings → MCP like any server; its
tools reach the AIs as `ai-face__<tool>` with the rules, "Used by", Enterprise read-only limit and approval cards every
server gets. The older links (FaceLink, the face socket, the `<face>` tag, the assistant's fixed AI Face reads and tool
marks, then mcp.json written by AI Face's own button) are gone; the git history keeps how they worked.

## Who decides what

- AI Face: which apps are connected (one key each), one switch per feature, the data range (rooms, accounts, calendars),
  its fixed rules (no sending, only events it made, its own confirmation and Undo). A feature that is off is not in
  `tools/list`; a change is announced with `notifications/tools/list_changed`, which the app follows. A key it does not
  accept gets a JSON-RPC error to `initialize`.
- AI Illuminati: per tool always allow / ask / block, which AIs use the server, the assistant's line and "others'
  writing" mark. Defaults as for every server: a tool marked `readOnlyHint` runs, the rest ask.

## Connecting

1. AI Face › Settings › AI › Connect another app… copies an entry with a new key:

   ```json
   {"mcpServers": {"ai-face": {"command": "/usr/bin/python3", "args": ["…/AI Face/ai_face_mcp.py"],
                               "env": {"AIFACE_KEY": "…"}}}}
   ```

2. AI Illuminati › Settings › MCP › Add Server…, paste, Add. It is saved in `mcp-servers.json` (0600, only this app
   writes it) and connects at once.

Connect another app… again (a new key, or the old one disconnected in AI Face): paste it under the same name. The editor
asks "Replace the settings of ai-face?", showing both commands; the switch, tool rules, Used by and the assistant's
settings stay (they are kept under the server's name). The key is in the environment, so the tool identity an approved
card checks does not change. Edit… has the same paste box.

A key AI Face refuses: the row shows "Not connected · The server refused the connection: <AI Face's words>", and the app
tries again only after a change, the switch, Reconnect or 10 minutes, not every 30 seconds.

Claude desktop import: a name already saved is skipped. Importing `ai-face` from Claude desktop before adding it here would
share Claude desktop's key (and its Disconnect); Connect another app… gives this app its own.

Codex runs switch off every MCP server in the account's `config.toml` (`CodexMCP.off`), as Claude runs use
`--strict-mcp-config`: tools reach a model only through the app's gateway.

## Tool names the app knows

Only the one-time update code below names AI Face's tools. Everything else treats `ai-face` as any server.

## The 2026-12 update (once per Mac)

The app no longer reads `mcp.json`, where AI Face's old Illuminati button wrote its entry (without a key the new AI Face
accepts). `ExternalMCP.stopReadingSharedFile()` runs once at start:

- If `mcp.json` had `ai-face`: the six face tools (`set_expression`, `get_expression`, `start_timer`, `cancel_timer`,
  `show_photo`, `show_clock`) are saved as always allowed for `ai-face`, unless the user set a rule (they ran on every
  reply before; a tool definition AI Face changes later is asked about again, as for any server). Settings › MCP shows
  "ai-face · Add it again" with Add Server… and Dismiss, and the inbox has the same item, until a server of that name is
  saved or the user dismisses it. No key is copied.
- The assistant's old AI Face sources, routine tools, "@app" solo rules and grants moved to the name `ai-face` earlier
  (AssistantApp `moveFace`); they work again once the server is added.
- `mcp.json` itself is left as it is.

Order for the user, on each Mac: update AI Illuminati (stable) and AI Face, then Connect another app… → Add Server… →
paste. If only AI Illuminati is new, ai-face is missing until it is pasted; if only AI Face is new, the old app's link
has no key and AI Face refuses it.
