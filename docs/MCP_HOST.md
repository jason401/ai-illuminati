# AI Illuminati as an MCP host: registering a local server

For apps that offer a local (stdio) MCP server and register it in hosts such as Claude desktop or Codex. AI Illuminati
reads the same shape from its own host file. AI Face uses this (docs/AI_FACE.md).

## The file

- Path: `~/Library/Application Support/AI Illuminati/mcp.json`. The folder exists once AI Illuminati has run.
- Shape: Claude desktop's `claude_desktop_config.json`:

  ```json
  {"mcpServers": {"my-server": {"command": "/absolute/path/or/name", "args": ["…"], "env": {"MY_KEY": "…"}}}}
  ```

  Other top-level keys and other entries are yours to keep. `command` is required (an absolute path, or a name found on
  PATH plus `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, `~/.cargo/bin`, `~/.volta/bin`, `/usr/bin`, `/bin`);
  `args` must be a list of strings and `env` an object of strings, or the entry is not used. URL (remote) servers are not
  read from this file; the user adds them in Settings › MCP › Add Server….
- Names: lower-case letters, digits and `-`, up to 16 characters, not `illuminati`. Another name is not used (Settings
  says why). Tools reach models as `<name>__<tool>`.
- Write it the safe way: read, change only your entry, write a temporary file in the same folder with mode 0600, rename it
  over `mcp.json`. The file must be owned by the user and not writable by group or others; a damaged file, or one others
  could change, runs none of its servers.
- AI Illuminati never writes this file. Remove your entry to disconnect.

## What happens

- Picked up within moments (the folder is watched; a 30-second check runs too). No restart.
- First run: a server name AI Illuminati has not run, or whose program changed, waits switched off. The user sees the
  command in Settings › MCP › "Added by other apps (mcp.json)" and in the inbox, and turns it on once. This is the
  equivalent of VS Code's trust prompt: writing the file is never enough to run a program.
- What is approved: `command`; `args` without secret flags and their values (a flag after the first plain argument whose
  name has the word key, token, secret or password: `--key`, `--api-key`, `--auth-token=…`); and every `env` variable with
  its value except secret ones (a name with one of those words: `MY_KEY`, `API_TOKEN`). A new key, in `env` or after
  `--key`, keeps the server on: it restarts with the new value at once, with its rules and approved cards. Anything else
  that changes (command, another argument, PATH or any other variable) asks the user again and resets its tool rules.
- The process: started as the user in the home folder, with HOME, USER, LOGNAME, LANG, TMPDIR, SHELL, PATH and your `env`
  (not the app's whole environment); MCP over stdio (`initialize` → `notifications/initialized` → `tools/list`, protocol
  2025-06-18). Stopped by closing stdin, then SIGTERM after 2 seconds, SIGKILL after 2 more. A server that quits is started
  again within 30 seconds.
- Refusing: answer `initialize` with a JSON-RPC error and its message is shown to the user; the app does not start it again
  until the entry changes, the user switches or reconnects it, or 10 minutes pass.
- Tools: the user sets each tool to always allow, ask or block; the default is "runs" for tools marked
  `annotations.readOnlyHint: true`, "ask" for the rest. Mark honestly: Enterprise chats get only read tools.
  `notifications/tools/list_changed` is followed. A tool whose definition changes loses its saved rule.
- Precedence: a server the user added in Settings › MCP under the same name wins; yours is listed as not used.
- AI Illuminati's own CLI runs (Claude Code, Codex) do not load servers from those tools' configs, so an entry you also
  wrote for Claude Code or Codex does not reach AI Illuminati's models twice.
