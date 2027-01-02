# Usage

## Accounts and usage limits

Open Settings (⌘,) → Accounts, add Claude or ChatGPT accounts, and authenticate through the provider's browser sign-in. Gemini uses a separate agy login. App-specific accounts have separate folders. Do not duplicate accounts by copying authentication files.

The menu shows per-account five-hour and weekly remaining limits and reset times. Available limits vary by provider and plan. Choose bar, ring, or card layouts in Settings, and hover over an account for additional limits.

Menu bar meters show one bar per account, in Settings order. Choose either the five-hour or weekly window as the menu bar's usage basis. An absent limit is distinguished from a failed reading. Monochrome ON means black and white; OFF means color.

Eye and halo animation can be disabled in Settings. The halo cycles from fully absent to bright and back, with a faster cycle while an AI response is running. macOS Reduce Motion stops the animation.

**Usage window.** Settings → Accounts → the chart button (**Show Usage**) opens real token counts read from the Claude Code, Codex and Gemini logs on this Mac: every token kind, by hour, model, session and project, kept after a CLI deletes old logs. **All Macs** (off by default) adds the sums your other Macs write to the sync folder. **Export CSV…** and **Export JSON…** save what the filters show.

## External tools

- Models on this Mac through [Ollama](https://ollama.com) (optional). Settings → Accounts → Add account → **Local Models (this Mac)…** opens a window with a recommended list (Gemma 4, Qwen, Llama, Mistral, DeepSeek-R1, Phi-4, gpt-oss and more) grouped by how well each fits this Mac's memory: **runs well**, **tight** (other apps may need closing) and **too big** (shown with **Show all**). **Show all** also lists every model family on ollama.com, with a size menu for each. Type a name (`qwen3:8b`) to download any model, even one not listed yet; its exact size is checked first. Sizes and memory are approximate. The recommended list lives in `app/resources/local_models.json` and the app fetches the latest one from the `stable` branch, so new models need no new app. Downloads run in the window with a progress bar and can be cancelled; the first one installs Ollama in Terminal when it is missing (with Homebrew, after asking, or its download page). Each model is its own entry, so call the one you want with @ (`@ollama`, `@local`, or part of its name such as `@qwen`). Models already on this Mac (downloaded in Terminal) appear under **On this Mac** with **Add to List** and a delete button. **Remove from list…** on an Ollama entry asks whether to delete its model files too. Needs Apple silicon. Only one model is ever in memory: answers take turns across chats, the others are unloaded before one loads, a vote takes one local model, and the last resort uses the one already loaded (else the first in the list). A model that cannot read pictures gets the text only. Settings → Chat → Settings by AI → **Instructions** is **Auto** at first: by the model's size, a small (up to about 4B) or medium (5–15B) model gets a short chat (who it is, how to answer, the saved facts that match the message, the last 6 or 10 turns as real chat turns, an 8K or 16K conversation and a 2,048-token answer) without the file protocol, and a large one (16B and up) the full app instructions with 32K and 8,192 tokens; **Full**, **Short + facts** and **Short** pick one by hand. A model with a shorter conversation limit uses its own. Each model family gets its makers' sampling settings (temperature, top-p, top-k); others keep their own or a common middle. It runs only on this Mac, without an account, key or usage limit. In plain chat it answers when called with @ and when every cloud account is out of usage; it also votes. With **Hands** (below) it works with tools; with Hands off it reads linked files through the app, cannot change files or search the web. It does not join discussions or collaboration. A model takes memory only while it is loaded: after a reply it stays for the time chosen in Settings → Accounts (the model's row, default 5 minutes; "right after each reply" unloads at once), and closing the chat window unloads it once no chat is answering. While loaded, the menu panel shows its memory with **Unload Local Model Now**, and the chat window's title bar shows its memory, the minutes until it unloads and, while it answers, the GPU. Settings → Chat → Settings by AI → **Use local models** turns them off entirely (left out of @, votes and the last resort). The Gemma 4 E4B and 12B entries made before keep their ids, chats and order.
- Local servers for models Ollama cannot run yet (MLX, a llama.cpp build, LM Studio…), in the same window under **Local servers**: any server on this Mac that speaks the OpenAI chat format (`/v1/chat/completions`). Only addresses on this Mac are accepted (`127.0.0.1`, `localhost`) and no key is sent. **Add…** on an example (from the `servers` list of `local_models.json`, empty for now; an example's × hides it, and **Show all** lists hidden ones with **Show Again**) or **Add Your Own…** opens an editor with the name, address, model name (**Check** lists what the server offers) and an optional start command. With a command the app starts the server when the model is called (in a login zsh, like Terminal; `$AI_ILLUMINATI_SERVERS` is a folder for its Python setup, and the log goes to `local-servers/` in the app's data folder) and stops it after the keep time, on **Unload Local Model Now**, before another model on this Mac loads and when the app quits; it also stops itself within a few seconds if the app is gone. Without a command, keep the server running yourself: the app then never stops it. The entry answers like an Ollama model (@, votes, the last resort, one model in memory at a time); pictures are sent, and asked again as text only when the server refuses them. Its row's ⋯ → **Server settings…** edits it; removing it touches no files.
- Hands of a model on this Mac (Settings → Chat → Settings by AI → **Hands**, on at first): the model answers with a tool loop, like the CLIs, in every chat (a plain chat works in its own folder, a project chat in the project). Its tools follow the same rules as the cloud AIs': read, search and edit files (a file is checked by its own syntax checker after each edit, and a file not read in this answer is never overwritten whole), find files by path pattern, kind, date and size or through Spotlight, list folders, a terminal where the CLIs get a shell (Write + execute, the AI's terminal switch on, once the answer's backup is made; writes only inside the writable folders and temporary folders, never in `.git` or the synced memory, no Git credentials, `rm` to the Trash, network only with full access), web search and page reading with the AI's web switch on, the registered test and diff in project work, and the app's other tools (memory, TODOs, ask_ai, Git, connected services such as Notion, Google Drive and Mendeley) found with `tool_search` and called with `tool_call`. It also keeps a task list for long work, can hand a broad search to a helper in a fresh context, and can ask you a question that lands in the Inbox. Web search uses SearXNG on this Mac (installed in the app's data the first time it is needed, in the background, and stopped after it has been idle); until it is ready, a cloud AI that may search and may see the chat searches instead, on its subscription. A model that cannot take tools answers with one reply as before. Turn Hands off per model to get the plain reply.
- Thinking of a model on this Mac: its row in Settings → Accounts has **Thinking ⌄** beside **Keep** (the same value as the Thinking column in Settings by AI). **Auto** keeps it off in plain chats (an answer in a second or two) and turns it on for project or TODO work, review, meetings, several views and ask_ai; **Off** and **On** hold always. gpt-oss cannot switch it off and offers Low, Medium and High instead (Auto: low in chats, medium for important work). Thinking goes to Ollama as `think` (only to models that list thinking) and to MLX as the chat template's `enable_thinking` or `reasoning_effort`; other local servers get nothing and show no menu. A reply that thinks shows **Thinking… N s**, waits up to 15 minutes and gets twice the length room on MLX.

- Claude: install and sign in through Claude Code's official tools. The app uses `~/.local/bin/claude`.
- ChatGPT: install OpenAI Codex CLI. The app checks `~/.local/bin`, standard Homebrew locations, and a supported ChatGPT app bundle path.
- Gemini: install and sign in through Antigravity CLI (agy). The app uses `~/.local/bin/agy`.

Availability, limits, and subscription support depend on each provider and organizational policy. A free software license does not make AI services unlimited or free.

## Plain chat

New chats start as a plain chat with one AI, like a desktop chat app. **Automatic** picks, among signed-in Claude and ChatGPT accounts with at least 10% of both limits left, the one that must spend its weekly limit fastest before its reset: pace = (weekly left − 10) ÷ days until the weekly reset (at least 6 hours; 7 days when the reset time is unknown, already past or the reading is 30 minutes old or older). So an account with 50% left that resets tomorrow (40) goes before one with 80% left and six days to go (11.7). A plan without a weekly limit (e.g. school Claude) counts 90, so it goes first while its five-hour limit has 10% or more, unless another account's pace is above 100 (e.g. 70% left with 12 hours to its reset). An Enterprise (school or work) account goes first when its pace is at least 90% of the best; a tie goes to the most five-hour left. Reviewers, meetings and TODOs keep their own order (the most weekly left; TODOs by surplus). The same account keeps answering while both of its limits stay at 10% or more. When it drops below that, or a reply fails because a limit was reached, another account continues from the saved chat history and the same folders; the chat shows the handoff. Replies appear as they are written (Claude streams text; Codex shows each finished step), with what the AI is doing next to the spinner. Once a chat is long, each answer also updates a short chat state (goal, user instructions, sources and files, current work, next steps) kept in the chat folder; an account that starts without a session it can resume gets that state, the last three turns, and the path of a file with every earlier turn, instead of the whole chat. If a reply is cut off by a usage limit, the next account receives what was written so far and completes it. Stopping keeps what was already written. Gemini never answers automatically. Type **@** to call accounts for one message: a numbered list appears (Gemini included); type to narrow it, press a number or Return to pick, ↑↓ to move, Esc to close. A picked name is one colored piece that ⌫ removes at once. With several names, they answer at the same time without seeing each other's replies: the first good reply is the main answer and the others are listed below it. In a project chat the first one works on the project and the others review it read only. The next message goes back to the chat's usual AI. When a message mentions YouTube, Gemini searches YouTube first and the answering AI receives its notes (agy reads video pages and search results, not the video itself). You can also pick the chat's members by hand from the menu under the message box. Check one and it answers every message. Check two or more and, in a plain chat, they all answer every message at the same time, as with @: one of them (the lead) may change files and the others get the folders read only. In a project chat the lead does the work and the others review it (see Review). The app picks the lead (the one who worked last while it has usage left, else the member with the most usage left) and keeps it; **Who does the work** in the same menu picks one by hand. The menu shows who works and who reviews. **Automatic** clears the checks. @ in a message replaces the checked accounts for that message only. Accounts that need sign-in or have no usage left sit out; if fewer than two remain, the usual single answer runs. Under the message box you can also pin the chat's **account**, **model** and **thinking**; all start at Automatic and apply only to that chat.

**Usage bar for TODOs near a reset.** TODOs may use usage that a reset would otherwise throw away; everything else keeps the user's share. A TODO account needs min(10, max(3, 5 × days until the weekly reset))% of its weekly limit left (10% two or more days before the reset, 5% one day before, 3% from 14.4 hours before) and 10% of its five-hour limit, 3% in the last hour before that reset. Plain chats, project chats and the AI picked for ask_ai, stand-in answers and meetings always need 10%. Among the accounts that pass, the one with the most surplus works first (surplus = the smaller of five-hour left − its bar and weekly left − its bar; a tie goes to the most weekly left), so an account close to its reset with much left goes first. The bar is never above 10%, and an unknown reset time, a reset already past or a reading 30 minutes old or older keeps 10%. A TODO that is already running is not stopped by the bar (the limit handoff takes over). The board's waiting text shows the bar in use, the lowest of the accounts that could take the TODO, e.g. "Waiting for a Claude/Codex account with 5% usage left (weekly resets in 1 d)".

**One answer, everyone, or work.** In a project chat with two or more members taking part, the app first sorts each message (without @): **one** when a single answer covers it (a question of fact about the code or the app, an explanation, a status check, a short follow-up, thanks), **all** when it asks for views (opinions, design choices, pros and cons, ideas, or the AIs together), and **work** when it asks to change the project or approves what was just discussed ("가자", "그걸로 하자"). Unsure between one and all, it picks all. Gemma 4 E4B on this Mac sorts it in about a second, whether or not it is checked (checked only means it answers too); it is taken out of memory right after unless it was already loaded. If Ollama is off, E4B is not downloaded, another chat is using the local model, or it does not answer within 10 seconds, the checked Claude or ChatGPT member with the most usage left sorts it without any tools. If nobody can, it is all. One: only the lead answers, the project read only. All: every member answers at the same time, and the project is read only for all of them (only the chat folder stays writable), with no review. Work: the lead works and the others review, as below; a "가자" after opinions gives the lead every opinion in the chat. A label above the answer shows the mode and who sorted it, and under the newest answer **Ask the others too** (after one), **Run as work** and **Ask for opinions** send the same message again, with its pictures, in that mode as a new turn (files a work answer already changed stay changed). With one member, or with @, nothing is sorted.

**Review.** There is no separate switch: a project chat with two or more members has review. The lead gets an `ask_peer` tool and asks another member (the other kind of AI first, Claude ↔ ChatGPT; in an Enterprise chat, one of its organization) before complex work (several files or about 100 lines, saved data, sync or publishing, concurrency, an uncertain design, or when you ask), at most twice per answer. When the lead's answer changed the project, a member who did not do the work reviews those changes (the commits made in the answer and the files it changed; your own earlier unfinished changes are left out). If it finds something, the lead weighs each point, fixes what is right in the same turn and says what it took and left; the fix is shown after the first reply under **After the review**. This happens once per message, with no second review. Questions that change nothing are not reviewed. Reviewers only read: their folders are read only and they get no tools. Opinions and reviews appear as one-line rows under the answer (click for the full text). Chats that had review turned on in an older version get the reviewer as a second member.

Mark Enterprise (school or work) accounts in Settings → Accounts: every cloud AI (Claude, ChatGPT, Gemini) has the checkbox, and a new account starts personal (older accounts keep what their name made them). Every chat is open to every account until you lock it: **Lock as Enterprise chat…** in the account menu under the message box (or right-click **New chat** → **New Enterprise chat…**). A locked chat cannot be unlocked. In it only Enterprise accounts of the organization it was locked for (the account name without the AI's name, so "Claude (School)" and "ChatGPT (School)" are one) and models on this Mac take part; nothing is sent to a personal account or another organization's account, and no personal account takes over when the usage runs out. AI chat search (`search_chats`, `read_chat`) never shows an Enterprise chat, but an Enterprise chat can still search open chats. The sidebar search runs on this Mac only and lists Enterprise chats too, marked **E**. What a chat sent to personal AIs before it was locked was already sent, and shared or project folders are also used by open chats.

Replies are shown with Markdown: bold, italics, code, links, headings, tables and `---` rules. A single `~` stays as written (`2~4GB`); only `~~text~~` strikes through.

**Shared folders** in the sidebar (**+ → Local Folder…**) are read as files by the AI of plain chats (AIs asked along and meetings read only; discussion modes do not get them); they are read only unless their pencil allows changes. A folder linked to a chat with **+ → Link folder** can be read, edited and deleted by that chat's AI; it is backed up before each answer (APFS clones), changed files are listed under the answer, and **Undo** restores the folder. Linked single files are read only. Each chat also has its own folder (right-click the chat → **Show this chat's folder**) where its AI saves new drafts and documents as Markdown.

## Chat title bar

The title stays centered over the chat whether the sidebar is pinned, hidden or peeking (a peek floats over the chat, so the title does not move). In a narrow window it starts beside the sidebar button. Click the project name for project info or double-click the chat title to rename it. The shield shows auto-approval time remaining (∞ means until turned off). An outline means off. The link or lightning bolt shows the folder count, with the bolt indicating full auto. These controls stay to the left of an open right panel.

## Sidebar: Working, Unread and Inbox

**Working** lists chats answering now. **Unread** lists answers, finished work and ordinary failures you have not opened (**Mark all read** clears it). **Inbox** holds what needs you: approval cards, TODO decisions and reviews, and requests the answering AI marked as needing your answer. An AI's request leaves the Inbox when you reply. (Beta: you can also take it out without replying, with hover ✓ or right-click on the Mac and a left swipe on the iPhone; this marks the chat read and can be undone once while it is the last turn. Approvals, TODO decisions and Apply/Reject cannot be taken out.) An approval that timed out can be asked again from its chat.

Sidebar lists start with 3 rows. **Show more (n)** shows how many are hidden and adds 5 rows per click. **Show less** returns that list to its first page. Change both numbers in Settings → Display → Sidebar (**Rows shown first**, **Rows per Show more**, 1–20 each). The iPhone page uses the same numbers. Expanded lengths reset on restart.

Pinned, Working and Unread scroll with the rest of the sidebar. Working keeps its own row limit. Pinned and Unread each have their own pages, as do Projects, each folder’s chats, TODO pieces, Recents, search results, copies from each other Mac, Spaces (including separate Later and Hidden lists) and local Shared folders.

**All TODOs** stays above the projects. Pinned projects come first. The open chat’s project gets an extra place. Inside a folder, chats answering now and running TODO chats fill the first places and remain visible even if they exceed the page size. Other ongoing TODOs and regular chats share the remaining places. An open chat further down stays visible too.

Expand **›n** to see meetings, agents, sub-rooms, coordinator steps and rooms together. Working entries (including steps in review) come first, then the rest by latest activity. Each coordinator step shows its ID and title from the plan. Hover for the full chat title.

## Asking other AIs and meetings

The answering AI can ask other AIs on this Mac for a view, a fact check or a review (`ask_ai`, at most 4 calls per answer; a card shows each call), or hand a decision with several reasonable options to a short meeting of your AIs (`convene_meeting`): they give first views, discuss once more only where they disagree, and write a result (conclusion, reasons, what you must decide). Meetings fold under their chat in the sidebar. Asked AIs and meeting members only read.

## Older team modes

Discussion, critical debate, collaboration and vote are no longer offered. Chats made in those modes open as plain chats; their earlier turns still show as they were. To get several views, check several AIs or call them with @, and ask for a debate or critique in the message itself.

Enter sends a message. Shift+Enter or Option+Enter inserts a newline. ⌘Enter also sends. During Korean input composition, Enter finishes the composed text. Stop cancels active requests.

Sessions are always kept for app-specific Claude/Codex accounts, so each AI receives only what is new. Gemini and some other paths may resend the full context.

Attach pictures using +, paste, or drag and drop. Image generation and sharing differ by provider; do not assume all tools provide the same capabilities.

Picture makers (Settings by AI): checked AIs draw every picture the other AIs need, in plain chats, team modes and project chats. ChatGPT and Gemini start checked and paint with their image tool (Gemini through agy, whose images are saved in `~/.gemini/antigravity-cli/brain/`); Claude and models on this Mac can be checked too and draw SVG. The checked AI with the most usage left draws; one that fails hands the picture to the next. Space pictures go only to ChatGPT and Gemini. The AI writes a picture request and the drawn image takes its place. In an Enterprise chat only makers of its organization draw; if every one of them fails, the request is shown instead. Charts of real data and diagrams that must be exact are still drawn by each AI. Uncheck all makers to have each AI draw for itself again.

## Materials and file permissions

Linking folders or files initially records paths and inventory. Files and pages are read when needed. Selected PDF/Office ranges can be converted to text or images; this is not a full rendering of the original Office layout.

- **Shared folders** (sidebar): read only, unless the folder's pencil allows changes.
- **Link folder (full access)** (`+` in a chat): the chat's AI may read, change, create and delete files there, with a backup before each answer and Undo; a Git folder with a remote becomes project work (below).
- **Chat folder:** each chat's own folder for drafts and documents.

Reviewers, asked AIs and meetings only read. Undo may refuse to overwrite files changed separately after the task, so keep independent backups. Only link materials you have permission to send to AI providers.

## Chat management

Use a chat's ⋯ or context menu to pin or delete it. Deletion cleans up the app-owned JSON, copies, and associated app-owned session and backup records. It does not delete original external linked files or guarantee deletion of provider-side records and every unrelated CLI session.

### Chats from other Macs

Settings → Chat → **Chats from other Macs** (off by default) shows chats from your other Macs read only, under **Other Macs** in the sidebar. Turn it on on each Mac with the same iCloud account (or pick the same folder on each). Each Mac writes copies only into its own folder (`AI Illuminati Sync/devices/<this Mac>/`) and only reads the others, so nothing is overwritten or merged.

- **Chats shown:** *Chosen chats* (default: pick them with **Show on other Macs** in a chat's ⋯ menu) or *All*.
- **Enterprise chats** (the ones you locked) are not copied unless you include them; turning that off, or locking a chat, removes their copies at once.
- A copy holds the messages, finished answers, summary and chat state. Pictures, linked folders, backups, results, sessions and the reply being written stay on the Mac they came from.
- **Continue on this Mac** makes a new chat here from the copy, still locked if it was an Enterprise chat, with no folders or project linked. Its first message starts a new session from the chat state and the turns after it. The original chat is unchanged; continuing again offers the chat you already continued first.
- The bar under a copy shows when it last changed and when this Mac last checked. iCloud may take a while to bring changes over.

## Language, updates, and reports

The app follows the macOS language: Korean on a Korean Mac, English otherwise. To pick one for this app only, use System Settings → General → Language & Region → Applications. The AI is instructed to follow the language of your latest message. Existing conversations, materials, and account names are not automatically translated.

Updates check stable (or main, with the Beta channel in Settings) and install only after a user action. If installation fails, inspect the update state and logs in the local app-data folder, but remove emails, tokens, personal paths, and private conversations before sharing a report. See the [security guidance](../SECURITY.md).

Updates fetch, test and build in a separate checkout while the app remains usable. Only replacing the installed app and restarting waits for active chats and material imports to finish. Replacement resumes when the work state changes, with a ten-second fallback check. The progress area shows when it last checked and a countdown; a prepared build is reused rather than rebuilt while waiting.

## Project work in plain chat

**Coordinator.** A project folder's menu → **Open Coordinator** opens a chat that reads the project, answers and gives orders to
other AIs in blank rooms (always on, no switch). The coordinator decides whether to go on in a room or open a new one, and
whether to test, merge and push; the app asks no confirmation, so work can reach the remote directly. See `docs/OPEN_ROOM_PLAN.md`.

In plain chat, open `+` → **Link folder (full access)**. A top-level Git folder with a remote becomes project work
(Git tools below); any other folder gets the same full access, backed up before each answer with Undo.
Claude or Codex can edit it and use app-hosted Git tools for status/diff/log, fast-forward pull,
explicit-path commit, and normal push to main or feature/fix/codex branches.
git_push only asks for the push (plain chats and TODOs): the app pushes once when the turn ends well, after the
review and its fixes, so only the final result reaches the remote (a failed push is the turn's error; the commits stay local).
The project permission remains attached to that chat until disabled from the same menu.
Project work uses the same instruction as any plain chat, plus the Git steps: the AI knows the shared folders
(read only here), can search the web with sources, uses pictures and AI Face, and keeps the chat state
summary in long chats. Whatever is added to plain chat reaches project work too.
Only one writer in this app may work on a repository at a time. External editors and agents
are not locked. On a usage limit, the previous attempt is cancelled and another supported
account continues the same files; no automatic stash, reset, checkpoint commit, or dirty pull.
Additional mentioned accounts review the completed work read-only.

Register build/test commands in `.ai-illuminati.json`, for example:

```json
{"version":1,"commands":{"test":{"executable":"/bin/zsh","args":["tools/tests/run_mode2.sh"]}}}
```

Each registered command requires an approval card and runs outside the AI sandbox with your
user permissions. Trust and review the project code before allowing it. A changed command or
working tree while approval is pending invalidates that approval. Stop cancels the process
group. Approval expires after 15 minutes; a project turn allows 45 minutes of active work
and at most 60 minutes including approvals. App restart preserves unfinished files and a
local journal, but does not automatically resume the task.

Approval cards appear right above the message box. While the AI works, the latest project tool
result shows under its progress line; afterwards the reply has a collapsed **project steps** list
with every tool it used in that turn, kept with the chat.

**Full auto** is the default for project work (turn it off per chat in `+` to confirm steps with cards): the AI runs any command without
approval cards, uses the network, runs registered commands directly and pushes main through the app's
`git_push`. Up to 8 hours, and the Mac stays awake. Still blocked: force push and history rewrites (its shell has
no Git/GitHub credentials and `git push` is refused), and permanent deletes (`rm` moves files to the Trash,
except temporary folders). These guard mistakes, not a deliberately malicious script.

Stable publishing always asks approval for the exact main SHA and remote shown on the card, in full auto too: ask in the chat
and the card appears; without a request the AI only reports what is ready to publish.
Ordinary push does not update stable. Undo is unavailable after commit or push; use Git to
review and revert those changes.

## TODO board

Click a project folder in the sidebar to open its board (**All TODOs** shows every project). Add TODOs there, or let any chat add one with `todo_add`. **Start this project** makes its drafts ready; ready TODOs run top to bottom, one per project folder and at most 4 across the app, keeping one answering place for you, on accounts with enough usage left (see the usage bar above). Each board has a run mode for questions and failures; the default, **AI decides, else park**, stops the list on a question, lets another AI answer or propose a fix after 15 minutes, and parks the TODO (the next one goes on) if that is declined, 30 minutes pass or it is stuck again. A TODO that needs you shows in the Inbox. **Mark as done** works from the board at any state.

### Splitting large TODOs

Always on. A TODO of a Git project that would take over an hour (or says "나눠서") may be split by its AI before it changes
any file: pieces of about 30 minutes (2 to 6 in all) placed right above the TODO, which itself becomes the finish.
The pieces run in order; each runs its related tests and commits without a push or a check card. The finish runs the
full tests, gets the review and pushes once. Outside full auto a card shows the estimate, the reason and each piece's
title, done-when line and files first; deny it and the TODO is done as one. In full auto there is no card.
On the board a piece shows "① · AI가 나눔" and the finish "마무리 · AI가 나눔 · 1/3"; the finish unfolds the split record
(estimate, reason, files of each piece).

Try it first on a small project such as AI Face. Limits for now: a push from another chat of the same project before
the finish also pushes the piece commits that are not checked yet (the finish shows "push 안 된 조각 커밋 n개");
a stuck piece holds the rest ("② 조각이 막혀 멈춤") until you answer or fix it; pieces cannot be edited, added or
re-split once made, and a TODO uses either a split or sub-rooms, not both.

## Memory and skills

Settings → Chat → **Skills & Memory**: **Use memory** (on by default) gives every AI a profile and saved facts (**Saved → Open…** shows them). Say "remember …" or "forget …" in any chat; each change has Undo. A fact saved in an Enterprise chat is given only in that organization's Enterprise chats (never to personal AIs, review meetings, the assistant or other Macs); every other fact goes to every AI, Enterprise accounts too. A fact classified as personal (food, hobbies, travel, investing, daily life) is given only when the message is about it (its words or its topic, e.g. lunch for a food fact), so a code chat gets none; core, work and unclassified facts always go. When a fact is left out (personal, or more than fit), the AI can look it up with `memory_search`.

**Manage skills…** opens the Skills window: procedures saved as `SKILL.md`, global or per project. The AIs see only each enabled skill's name and description and read the body when needed. You can turn skills on and off, edit them, delete them with Undo and lock them (🔒). With **AI memory proposals** on, an AI that thinks something is worth keeping proposes it with its evidence; when the app is idle, a hidden review meeting of your AIs adds, changes or drops proposals. Changes to locked skills and to your own facts wait in the Inbox. **Sync skills & memory** (off by default) shares global skills and memory with your other Macs through iCloud Drive; project skills and project memory stay on each Mac. What is sent where: [PRIVACY.md](../PRIVACY.md).

## Connections (MCP, Google Drive, Mendeley, AI Face, Mac control)

The **MCP** tab of Settings lists the built-in and added servers.

- **Google Drive:** Shared folders → **+ → Google Drive…**, then sign in with Google. A new connection is read only; the pencil allows Drive's write tools.
- **Remote MCP servers:** add a server URL (Streamable HTTP) and sign in with OAuth when it asks. Each tool can be always allowed, asked or blocked; tools that only read are allowed at first, others ask. Enterprise chats get only the read tools of outside servers.
- **Mendeley:** built in, no outside server. Reading is allowed; writes ask first unless you choose Always allow, and deleting for good always asks. Details: [MENDELEY.md](MENDELEY.md).
- **AI Face:** connects when the AI Face display is there; see [AI_FACE.md](AI_FACE.md).
- **Mac control:** screenshots, clicks, keys and typing in other apps. On by default for all AIs (Settings by AI → For all AIs → What AIs can use); **View screen** is on or off, **Mouse & keyboard** and **Open apps** can also **ask** (a card once per app per answer); on, settings, Keychain, terminals and code editors still ask. AI Illuminati's own windows and password fields are always refused, and your own mouse or keys pause the AI.

## iPhone page

Settings → Chat → **Connect iPhone** → **Open…**, then **Use chats on iPhone** (off by default), turns on a page served by this Mac and shows a QR code with its Tailscale address. With Tailscale signed in on the Mac and the iPhone, open it in Safari (or add it to the Home Screen). The page lists the Mac's chats with the same folds as its sidebar, opens chats, sends text and photos, answers approvals, and shows the Inbox, usage and Project info (read only); it can also update this Mac. The page listens on `127.0.0.1` only and Tailscale (`tailscale serve`) brings it to your tailnet; every request needs the key in the QR code, so do not share the code. **New QR** makes the old code stop working.

## Spaces

A Space is a small HTML mini-app kept in its own folder (up to 1 GB with its pictures, 30 versions). Ask any chat to make or change one by name. **Export** writes one standalone HTML file that runs in a browser without the app (a folder when it is over 50 MB).
