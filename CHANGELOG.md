# Changelog

## Unreleased (since 0.2.0)

The `stable` branch has everything below except the items marked **(Beta)**, which are on `main` only (Settings → General → Updates → Channel → Beta). The app's build version is 0.3.0; no 0.3.0 release package has been published yet.

### Chat
- New chats are plain chats: one AI picked by usage left, handed to another account on a limit or a failed reply.
- `@` calls accounts for one message (by typed name); several called AIs answer side by side.
- Members: check AIs to have them answer every message; in project chats the lead works and the others review.
- Each project message is sorted into one answer, everyone's views, or work; **Run as work** and **Ask for opinions** send it again in another mode.
- Account, model and thinking per chat under the message box, all Automatic by default.
- `ask_ai` lets the answering AI ask other AIs for a fact check, review or opinion; `convene_meeting` holds a short meeting of your AIs and writes its result.
- Messages sent while an AI answers wait and are answered together.
- Find in chat (⌘F), search across chats, per-chat notes, dates and times, Copy buttons, Markdown headings and tables; image files an AI writes as `![name](path)` show in the chat.
- Sidebar: projects as folders, Pinned, Working, Unread, Inbox and Other Macs; a chat's meetings fold under it.
- Sidebar lists start with 3 rows. Each **Show more** adds 5, and **Show less** returns to the first page. Settings → Display → Sidebar sets both numbers for Mac and iPhone.
- Pinned and Unread now scroll with the sidebar. Projects, TODO pieces, Spaces, Later, Hidden and local Shared folders have independent pages. Working keeps its existing limit.
- Pinned projects come first and the open chat’s project always has a place. Answering chats and running TODOs count toward the first page but stay visible. Other ongoing TODOs share the page with regular chats.
- **›n** combines meetings, agents, sub-rooms, coordinator steps and rooms by activity, with working and in-review entries first. Steps show their ID and plan title.
- Approval requests reach you outside their chat (menu bar count, banner, optional notification).
- **(Beta)** Inbox: take an AI's request out without replying, with Undo.
- **(Beta)** Sidebar search lists the newest chats before you type, then the newest that have every word (with how long ago and how many in all), paged like the other sidebar lists.
- Long chats keep a short chat state so another account can continue without the whole history.
- Team modes (discussion, debate, collaboration, vote) and the poker game were removed; old chats still open.

### Projects and TODOs
- **(Beta)** TODO도 Goal 체크리스트로 끝까지: detail의 할 일·완료 기준을 앱이 체크리스트로 만들고, 남은 항목이 있으면 끝내지 않음. 사용자만 할 수 있는 항목은 끝에 한 번 물음.
- **(Beta)** Chat goals: project work keeps going until the checklist you agreed on is done (each item with a commit, test or file) or waits on you; an early "done" is sent back, another AI takes over when nothing moves, and the next turn starts by itself after the time limit, a usage reset or a restart. Work no longer turns into a read-only answer while another chat uses the project: it waits and starts.
- **(Beta)** The chat goal is one card right above the message box, as wide as it and outside the scroll: folded to the item in progress, what runs in it now and its time, or why it waits (a usage reset, your part, an error, paused); unfolded, every item with its evidence and how long it took (three rows in a short window). It unfolds by itself when the goal stops or needs you and folds when an approval, TODO or waiting message shows above it; a Goal turn's steps fold into one line of what it did to the goal. Pause and go on are on the card, ending it in its … menu.
- **(Beta)** The TODO board is free while another chat or TODO changes the project: any chat adds, changes, reorders, makes ready or cancels (`todo_edit` state `cancelled`) the TODOs you ask for; only a running TODO stays locked. When the AI wrote them, no busy card offers its answer as one more TODO.
- New project from a chat or the + menu: folder, Git, GitHub repository and linked chat; documents-only projects.
- Project info: the rules files the AIs read, links, folders, and shared project memory.
- Review by another kind of AI (`ask_peer` before complex work, a review after changes); the final result is pushed once after the review and its fixes.
- Full auto by default for project work (up to 8 hours, Mac kept awake); stable publishing always asks.
- Steps of a project turn (`work_plan`) with live progress.
- TODO board with a scheduler: up to 4 TODOs at once, a usage bar that lowers near a reset, Inbox decisions with stand-in answers by another AI, `todo_add` from any chat, run modes per board.
- Large TODOs split by the AI into pieces (experimental, off by default); sub-rooms for parallel parts of one task.

### Memory and skills
- Long-term memory: profile and saved facts, remember / forget / correct from a chat, Undo history.
- Skills: global and project `SKILL.md` stores with on/off, 🔒 lock, history and Undo; a Skills window.
- AI proposals go to a candidate queue; an idle review meeting adds, changes or drops them; changes to locked skills and your own facts wait in the Inbox.
- Sync skills & memory between Macs through iCloud Drive (off by default).

### Models on this Mac
- **(Beta)** The Models on This Mac window is now **Models**: a Cloud tab lists each cloud account's models (↻ reads the CLI's list again) and what uses each one, and Roles also picks the chat routing model and the local screen model.
- Any Ollama model: recommended list grouped by memory fit, the ollama.com list, in-app download and delete.
- Local OpenAI-compatible servers (MLX, llama.cpp, LM Studio) with an optional start command.
- A model takes memory only while loaded; the menu shows it with **Unload Local Model Now**.
- **(Beta)** Instructions by model size (Auto, Full, Short + facts, Short) and each family's sampling settings.
- **(Beta)** Thinking per model (Auto, Off, On; gpt-oss Low to High).
- **(Beta)** One Local section in the menu with engine tags, a memory and GPU chip in the chat title bar, tokens per second and first-word wait under each answer.
- **(Beta)** MLX models on one Mac or two over Thunderbolt (untested on two Macs).
- **(Beta)** Local model "hands": a tool loop for reading, searching and patching files (`illuminati-agent`).
- **(Beta)** Picture models on this Mac in one place under Illuminati: pick Z-Image or Qwen-Image in Illuminati's model menu and that chat's messages are drawn as written (like `/draw`, which still works in any chat). When an AI asks for a picture, Settings by AI → Illuminati's picture maker sets this Mac's place: **Last** (default: after the cloud picture makers with enough usage left, so it draws when they run low or fail, and says so under the answer), **First** or **Off**. The per-chat 🖼 Illuminati pictures switch is gone: chats that had it on by hand follow this setting now, so pictures may use ChatGPT or Gemini usage again. Every picture maker gets the same request (an English paragraph and a ratio, words in quotes; Qwen-Image draws quoted words when the Mac takes over).
- **(Beta)** Settings → Accounts → Local Models lists the picture models with their size, counted in the total (the MLX tab too), and reads Ollama's models and sizes from disk while Ollama is off.
- **(Beta)** Hands on by default, in plain chats too, with the cloud AIs' rules: finding files (path, kind, date, size, Spotlight), a syntax check after each edit, a terminal where the CLIs get a shell, web search (SearXNG on this Mac, a cloud AI's search until it is ready) and page reading, the app's other tools through `tool_search`, a task list, a helper for broad searches and questions to the Inbox.

### Connections
- Google Drive under Shared folders, through Google's official Drive MCP server.
- Remote (URL) MCP servers: Streamable HTTP, OAuth sign-in, per-tool rules; Enterprise chats get read tools only.
- Mendeley built in: library search and reading, PDF check and save, reference check that adds a paper from a DOI or link with its free PDF, folders, notes and highlights; per-tool rules.
- AI Face: a mood per chat, timer and the face's own tools.
- Mac control: screenshots, clicks and typing, with off / ask / on per AI.
- **(Beta)** Eye: a model's `click_type` on a numbered control is done (click, then type) instead of ending "The model's action cannot be done"; every answer the cloud prompt shows is tested to become an action.
- **(Beta)** Eye: tests run a cloud step through a fake `claude` (call, picture file and its removal, reply, action) and the goal loop's decisions with a fake brain; those decisions moved out of the screen loop unchanged.
- **(Beta)** Eye: on a cloud step, a changed target, an answer that cannot be done, an action not done or the same input again goes back to the model with a "Not done" note (3 times a goal) instead of ending the goal; your no, Esc, missing permission and refused risky actions still end it.
- **(Beta)** Eye: a cloud answer's numbered target is found again right before acting (it may have moved or been renumbered while the answer came; gone goes back to the model), and after a cloud action the next look waits up to 1.5 s more for the screen to stop changing.
- **(Beta)** Eye: the cloud model may answer up to four actions at once, one per line (none after one that opens an app, page or dialog; done, ask, say, wait and point alone).
- **(Beta)** Eye: a cloud answer's lines are done one after another with every check, and the rest is dropped (the model looks again) when the screen changed beyond the last line's field or its result could not be confirmed; a cloud goal makes at most 8 calls and 20 actions.
- **(Beta)** Eye: with Claude, a cloud answer's first line is done as soon as it is written while the model writes on, not after the whole answer; a dropped rest stops that call at once, and the panel and eye.jsonl show the time to the first action.
- **(Beta)** Eye: the cloud model can open a website with `open_url` (http or https only; no scheme gets https; javascript:, file: and spaces are refused), and an `open_app` that names no installed app goes back to the model with "No app named X; if it is a website use open_url".
- **(Beta)** Eye: when the cloud model says a task is done, the same model looks at the settled screen once more; if the goal is not reached yet it goes on with the reason (at most twice a task; questions and the local model are not checked, and a failed check counts as done).
- **(Beta)** Eye: when the transcriber holds a sentence 5 s without finishing it, a whole sentence (an end mark, or 줘/해/해봐/요/까, two words or more; a piece after the last end mark is left out only when it repeats what was said) goes on as the goal instead of "I could not hear that well", and its late transcript is not run again; eye.jsonl records each stall by length and last character only.
- **(Beta)** Eye: a search said with its command after it ("오늘 뉴스 검색 좀 해봐", "검색을 해줘", "검색하기") searches only the words before it (a query naming 검색 keeps it), and the Eye panel and model no longer get the chat AIs' tool hints such as "take mac_screenshot again".
- Spaces: mini-apps a chat makes and edits, exported as standalone HTML.
- **(Beta)** ModelHub for other apps: a signed app on this Mac can use your models through a local socket (`modelhub.sock`) after you allow it once on a card (never auto-approved). It gets models only (no tools, folders or web), school and work accounts are never used, its usage shows under its name, and Settings lists the apps you allowed to remove or block them.
- **(Beta)** Eye of Providence as its own app (`apps/eye-of-providence`, built and tested apart, `/Applications/Eye of Providence.app`): its own permissions, settings and history, a 400 pt menu-bar panel, models only through ModelHub, off until you open it and quits after 15 idle minutes. AI Illuminati no longer includes its panel, hotkey, voice permissions, phone controls or history writer. Earlier local records remain read-only. Chat Mac tools keep their per-account switches.
- **(Beta)** Assistant web: it searches and reads pages without a card; where a link came from and whether the turn read private writing decide direct read, a clean web run (web tools only, a checked 600-character goal) or skip; 5 searches and 6 reads a turn, 3 and 3 alone (docs/ASSISTANT.md "Web").

### iPhone and Macs
- **(Beta)** iPhone 권한 screen: tap the Mac's name at the top for what runs without cards (with Off and Turn all off), auto-approval, Eye's hands, Settings by AI and the macOS permissions (to look at). Only the iPhone you pair by typing its 6 digits on the Mac may change them; widening asks once more, and every change is logged and announced (permission-changes.jsonl).
- **(Beta)** An AI's command that would change a permission switch (defaults write, the settings file) always waits for you, even with auto-approve Everything. The Keychain seal on the switches and the phone page's key in the Keychain were taken out again: when the Keychain could not be read, auto-approve and Settings by AI could not be changed and the iPhone page stopped. If the iPhone link stopped working with that version, scan the new QR on the Mac.
- iPhone page through Tailscale: chats, photos, approvals, Inbox, usage, Project info (read only), update this Mac.
- **(Beta)** iPhone: pick a chat's account, model and thinking; Return sends.
- Chats from other Macs through iCloud Drive, read only, continued as a new chat.

### Accounts, usage and updates
- Enterprise mark for every cloud AI; lock chats or whole projects as Enterprise or Personal.
- Usage window with real token counts from the CLI logs; All Macs optional; CSV and JSON export.
- Pick each account's model in Settings by AI.
- Update channels: Stable (default) and Beta (`main`); updates are prepared while you use the app.

## 0.2.0 — 2026-10-31

First public source release.
