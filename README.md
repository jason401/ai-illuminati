# AI Illuminati

**A macOS menu bar app that shows the limits left on your Claude, ChatGPT/Codex and Gemini subscriptions, and lets several AIs work together in one chat window: chats, project code, TODO lists, files and papers.**

Free and open source · **MIT License** · macOS 13 or later · English / Korean

> The app is free. AI features require each provider's CLI and an eligible account. Subscription fees, usage limits, and service terms are set by each provider. This is not an official product of Anthropic, OpenAI, or Google.

<p align="center">
  <img src="docs/images/chat-overview.png" width="800" alt="Chat window with made-up projects in the sidebar and two AIs answering the same question side by side">
</p>

## Features

Features marked **(Beta)** are on the `main` branch (Settings → General → Updates → Channel → Beta) and not yet on `stable`.

### Usage at a glance
- **Per-account limits:** five-hour and weekly limits left, reset times, several accounts per provider, in card, bar or ring layouts.
- **Animated menu bar:** one meter per account, color or monochrome, an eye that looks around and a golden halo that pulses while an AI answers. Respects Reduce Motion.
- **Usage window:** real token counts read from the CLIs' own logs on this Mac, by hour, model, session and project; optionally added up across your Macs.

### One chat, several AIs
- **Automatic pick:** a chat answers with the account that has the most usage left and hands the chat to another account when a limit is reached or a reply fails.
- **Call or check AIs:** type `@` to call any account for one message, or check several members; they answer at the same time. In a project chat the app sorts each message into one answer, everyone's views, or work.
- **Per-chat choices:** account, model and thinking under the message box, all Automatic by default.
- **Up to 5 chats answer at once.** The sidebar shows what is **Working** and **Unread**, and an **Inbox** of approvals, TODO decisions and questions that need you.
- **Asking other AIs:** the answering AI can ask another kind of AI for a fact check or review (`ask_ai`), or hand a design question to a short meeting of your AIs.
- **Pictures:** attach or paste images; picture-maker AIs draw for the others.

### Projects and TODOs
- **Project work:** link a Git folder and the AI edits it, runs your registered test and build commands, uses app-hosted Git tools, gets its changes reviewed by a different kind of AI, and pushes once at the end. Folders are backed up before each answer, with Undo.
- **New project:** a folder, Git repository, GitHub repository and linked chat in one step, or a documents-only project.
- **TODO board:** queue tasks per project; ready TODOs run one after another (up to 4 at once across the app), preferring usage a reset would otherwise throw away. A TODO that waits for you moves to the Inbox, and another AI answers in your place after 15 minutes.
- **Project info and memory:** the rules files the AIs read (`AGENTS.md`, `CLAUDE.md`), linked folders, and notes the AIs of a project share.

### Memory and skills
- **Memory:** a profile and saved facts every AI reads; say "remember …" or "forget …" in a chat, with Undo.
- **Skills:** reusable procedures (`SKILL.md`), global or per project. AIs may propose new ones; a short review meeting of your AIs decides when the app is idle. Locked (🔒) skills and your own facts change only with your approval.
- **Optional sync** of global skills and memory between your Macs through iCloud Drive (off by default).

### Models on this Mac
- **Local models** through Ollama or any local OpenAI-compatible server (MLX, llama.cpp, LM Studio): a recommended list sized to this Mac's memory and in-app download. They answer when called with `@` and when every cloud account is out of usage.
- **(Beta)** Thinking per model, instructions sized to the model, a memory and GPU chip in the chat title bar, tokens per second under each answer, and MLX models on one Mac or two over Thunderbolt (experimental).

### Optional connections (off until you add them)
- **Google Drive** and **remote MCP servers** with OAuth sign-in, with a rule per tool (allow, ask or block).
- **Mendeley**, built in: search and read your library and PDFs, check a reference, add a paper from a DOI or link with its free PDF, folders, notes and highlights. Writes ask first unless you allow them.
- **AI Face**, a small desk display that shows each chat's mood.
- **Local MCP servers from other apps:** an app registers its server in `mcp.json` the way it does for Claude desktop; it runs after you turn it on once ([for app makers](docs/MCP_HOST.md)).
- **Mac control:** screenshots, clicks and typing in other apps, per AI: off (default), ask, or on.
- **Spaces:** small HTML mini-apps a chat builds and edits, exported as standalone files.

### iPhone and your other Macs
- **iPhone page** through your own Tailscale network: chats, photos, approvals, Inbox and usage in Safari, without an App Store app.
- **Chats from other Macs:** read-only copies through iCloud Drive, continued as a new chat on this Mac (off by default).

### Enterprise lock
- Lock a chat or a whole project to the school or work accounts of one organization; nothing in it is sent to personal accounts.

See [what changed since 0.2.0](CHANGELOG.md) and the full [usage guide](docs/USAGE.md).

## Screenshots

These are **app views rendered with made-up accounts, projects and chats** (`tools/render_screenshots.sh`). They contain no real accounts, conversations, files or paths.

<p>
  <img src="docs/images/menubar.gif" width="160" alt="Menu bar mark and three account meters: the eye looks around, then the halo pulses while an AI answers">
</p>
<p>
  <img src="docs/images/usage-panel.png" width="400" alt="Usage menu with three made-up accounts: five-hour and weekly limits left and refill times">
  <img src="docs/images/settings-accounts.png" width="334" alt="Account settings with made-up Personal and Work accounts and a local model">
</p>
<p>
  <img src="docs/images/project-work.png" width="400" alt="A finished project turn: steps, the review by another kind of AI, tests and one push">
  <img src="docs/images/todo-board.png" width="400" alt="TODO board of a made-up project: running, waiting for an answer, ready and draft TODOs">
</p>
<p>
  <img src="docs/images/inbox.png" width="560" alt="Inbox beside the chat: an approval, a TODO decision and a question from an AI; Unread chats in the sidebar">
  <img src="docs/images/iphone.png" width="200" alt="iPhone page: Inbox with an approval, pinned chats and projects">
</p>

## Download and installation

Download **[AI-Illuminati-0.2.0-source.zip](https://github.com/jason401/ai-illuminati/releases/download/v0.2.0/AI-Illuminati-0.2.0-source.zip)**. **The ZIP is the only download needed for installation.** It installs 0.2.0; the app's updates then come from the `stable` branch, which has every feature above that is not marked Beta (Settings → General → Updates).

`SHA256SUMS` is an optional text file for checking download integrity. The installer does not require it. See [GitHub Releases](https://github.com/jason401/ai-illuminati/releases) for all assets.

**This is a source installation package**, not a ready-to-run `.app` or DMG. The current installation and update system preserves a local signing identity on each Mac. No maintainer signing keys or account credentials are distributed.

1. Prepare Xcode Command Line Tools and Python 3 on macOS 13 or later. Run `xcode-select --install` to open Apple's installation prompt.
2. Extract the ZIP. If you want to verify its integrity first, see the optional checksum section in the [installation guide](docs/INSTALL.md).
3. Run **`Install AI Illuminati.command`**. It downloads the official repository's **`v0.2.0` tag** into a new folder, prepares local signing, and builds on your Mac. Initial compilation takes time.
4. If AI Illuminati is already running, finish active work and quit it first. The candidate migrates to `/Applications/AI Illuminati.app`.
5. Add accounts in Settings → Accounts using each AI tool's official browser sign-in. Do not enter passwords or API keys into this app.

A paid Apple Developer account is not required. However, the app has **no Apple Developer ID signature or notarization**, so macOS may block it. After confirming that the download is from the official source and deciding you trust it, use System Settings → Privacy & Security → **Open Anyway**. This does not guarantee safety. Do not disable Gatekeeper or SIP or remove quarantine attributes in bulk. See [Apple's guidance](https://support.apple.com/en-us/102445).

### Install directly from Git

```bash
git clone --branch stable --single-branch https://github.com/jason401/ai-illuminati.git
cd ai-illuminati
zsh tools/setup_signing.sh
zsh tools/build_app.sh
```

Signing setup creates a local code-signing certificate and private key on your Mac. Approve any macOS prompts yourself. Do not share the private key or upload it to GitHub. To build without opening the candidate, use `zsh tools/build_app.sh --stage`.

On `main`, **Install AI Illuminati.command** in an official Git checkout downloads a fresh copy of that channel. The published 0.2.0 ZIP still installs its pinned tag.

On macOS 14 or later, builds from this revision and **Update Now** also install **Eye of Providence** next to AI Illuminati when its sources are present. It stays closed until you open it. Approve its own macOS permissions on first use; it connects to AI Illuminati's ModelHub by itself, with no approval card. If it is running, the next update check after it quits can finish the prepared swap. If the candidate is unavailable, use **Update Now** again. A failed companion build leaves the main installation usable. See [the companion guide](apps/eye-of-providence/README.md).

Claude Code, Codex, and Antigravity CLI (agy) are **separately installed and licensed tools**, not included in this package. Codex is located in supported standard executable paths or a supported app bundle. See [usage and prerequisites](docs/USAGE.md).

## Privacy and permissions

- The app reads local authentication information to check usage. AI requests go through the corresponding provider's CLI or service. **This is not an offline-only app.** Linked materials, memory and the list of skills may be sent to the AI provider that answers.
- Account lists, conversations, image copies, backups, memory, skills and update source are stored under `~/Library/Application Support/AI Illuminati`. App-specific CLI accounts are under `~/.ai-illuminati`. Sign-ins for Google Drive, MCP servers and Mendeley are stored in macOS Keychain. Provider CLIs may keep their own session records.
- API keys are not required. Follow each provider's sign-in process, service terms, and organizational policies.
- Project work in **full auto** (the default) runs commands and changes real files without asking at each step. Review permissions and changes, and keep independent backups of important files.
- Sync, the iPhone page, Drive, MCP servers, Mendeley and Mac control are off until you turn them on. [PRIVACY.md](PRIVACY.md) lists what each one sends and where.
- Do not include emails, credentials, real conversations, or personal paths in public screenshots, logs, or issue reports.

See [SECURITY.md](SECURITY.md) for reporting guidance and sensitive-file handling.

## Updates and development

Installed apps check the public `stable` branch, or `main` with **Settings → General → Updates → Channel → Beta** (new changes arrive there first and may be broken; going back to Stable updates once `stable` catches up with the version you run). When automatic checks are enabled, checks run about 60 seconds after launch and every three hours. **Update Now** starts tests, a local build, and installation. Command Line Tools, Python, and the existing local signing identity remain required. The app does not automatically modify developer checkouts.

Detailed instructions: [docs/USAGE.md](docs/USAGE.md).

```bash
zsh tools/tests/run_mode2.sh
python3 tools/tests/check_signing.py "/Applications/AI Illuminati.app"
```

Some tests need access to the macOS pasteboard. The default regression suite does not call live AI models.

## AI-assisted development

The maintainer sets the direction and requirements. **Claude Code, OpenAI Codex, and other AI development tools assisted with implementation, review, and testing.** AI-generated work can contain mistakes. Users should review account access, materials, file permissions, and actual changes.

## License

**Copyright (c) 2026 jason401. [MIT License](LICENSE).** Free use, modification, redistribution, and commercial use are permitted, provided the copyright and license notices are retained. The software is provided without warranty.

External AI services, separately installed CLIs, Apple system components, and trademarks have their own terms. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
