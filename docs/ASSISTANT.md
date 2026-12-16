# Assistant

Turn it on in **Settings → Accounts → Assistant** (the card under the accounts), then choose a name and style. The
assistant appears at the top of the chat sidebar. **Details…** (or the slider button in the lane) opens the assistant's
settings window: Overview, Self, Engines, Routines, Sources, Connections, Limits, Memory and Change history. Its name,
style, rules, memory and conversation belong to the assistant; each reply names the Claude, Codex or Gemini account
that produced it. The engine order starts with personal Claude. Gemini is listed only for an account whose terminal
and web are turned off in Settings by AI, because its own tools cannot otherwise be confined.

## Memory: it keeps your days in mind
The host Mac reads the calendar (14 days back to 60 ahead by default), mail headers (30 days), open TODOs and the
sources you added on its own clock, with fixed queries and no AI (no quota). iMessage and KakaoTalk are off until you add them; a new
install reads only the TODO board. The calendar, mail, iMessage and KakaoTalk come through AI Face: without it (or with its switch
off) they are not read at all, no failure piles up, the board keeps their old lines marked with when they were last
read, and the morning brief starts with "캘린더 확인 못 함 (AI Face 연결 안 됨)" and plans from the TODOs only. Your
ticks stay; reading starts again once AI Face is back. Changes go to a **digest** that has no tools: a local model first, a cloud account
within its own daily limit, or none (then only your important senders and words decide). Its JSON is checked line
by line; it can add or close facts but never close what you said yourself.

Every turn gets the **board** (`now.md`): today and tomorrow, the next 14 days, what is in progress, deadlines and
people, recent decisions, recent mail headers, TODOs and your added sources, each with how old it is. When you say something is
done, decided or changed, the assistant saves a fact and a "Remembered" chip with Undo appears under its answer.
Facts are never deleted by the assistant: a change closes the old line. `assistant_lookup` searches everything on
file (expired facts, all snapshots, week summaries, the lane); live reads (mail bodies, a server's tools while you are there)
come last. The night turn adds what the day's talk left out, asks one morning question about facts that disagree,
and writes a week summary on Sundays. The Memory section shows the board and every fact, with Edit and Forget.

## Routines: your own list
**Routines** is a list you own: add one yourself, start from a template (morning brief, evening review, check
every 2 hours, weekly plan, important contact) or ask in the lane ("매주 월요일 9시에 주간 계획 짜 줘"). Each routine
has a name, when it runs, the sources whose new lines go into its turn, instructions in your own words, what it may
write without a card, and whether it skips when nothing is new.
- **When**: at a time (days of the week), repeating (every N minutes between two times, days of the week; never more
  often than **Limits → Repeating routines at least N min apart**, 60 by default), or **on a change** (it wakes when
  its sources change and the digest says it matters, or at once when a changed line has one of its words, e.g. Martin,
  deadline). The old Watching switches are change routines now; finished jobs and quota resets stay app alerts.
- **Sources**: only the lines new since its last run go in, as outside data (the board always goes in). With
  **Skip when nothing is new** a repeating routine takes no turn at all and the day note says so.
- **Without a card**: calendar blocks proposed in that routine's own turns start at once, even after reading mail or
  messages (you chose it for that routine); everything else stays a card, and sending or deleting always is.
- **Tools without a card**: the tools (Gmail labels, a Notion page update…) that routine's own turns call without
  asking, even after reading mail. Pick them in the editor, or ask the assistant for a routine: its one routine card lists
  the tools it needs, so nothing has to be found in Settings → MCP. A listed tool that was off comes on as *Ask* when
  you approve or save (other chats still ask). One the server marks destructive (removes or overwrites: trash, unlabel)
  asks each time and stays off until you switch it on there; once on, you (never the assistant) can tick **Always allow**
  for that routine. The tick is kept with the tool's definition: if the server changes the tool, it asks again until you
  tick it again, and a tool the assistant drops and lists again loses it. A tool set to *Always allow* in MCP runs at once
  anyway in a turn that read no mail. 📌 **Fixed arguments** (a JSON object, or a list of them) narrow a tool: a call
  with other values comes as a card (a Notion page only in Meeting Notes, mail only to you).
- **Night summary and memory tidy** is always listed and always on: memory depends on it. Only its time and name change.
- From the lane, adding a routine, turning one on, more days or runs, new instructions, card-free writes and tools come as a
  card; pausing, removing, fewer runs or sources apply at once with an Undo chip. The iPhone board panel turns routines
  on and off. A new install starts with the morning brief and the night pass only.

**Sources** has three groups: in the app (TODO), needs AI Face (calendar, mail, iMessage, KakaoTalk) and added by you: one
**read tool** of an MCP server you connected in Settings → MCP and set to *All AIs + Assistant* (a Notion database, a
WhatsApp or Slack reader), called by the app with the arguments you fixed, every N minutes. A row that cannot
be read now is grey with why and **Open** (Settings → MCP). **Fields** picks which fields of a JSON answer each line
shows, in order. **Preview** reads twice: lines that differ between the two reads (a time, an unread count) would look
new on every read, so leave them out with a pattern. **Ask the Assistant** lets it look around a connected server and
post an add-source card; it can only ask for a new source by card.
KakaoTalk reads the room list (`kakao_chats`, 30 rooms, every 30 min; the unread count alone is no new line) and
needs AI Illuminati switched on in AI Face Settings → KakaoTalk, else its row says so. The lane may also call
`kakao_chats`/`kakao_read`/`kakao_search` like the iMessage reads (outside writing).

Notion has no special place (2026-12): it is one MCP server like any other. Its lines are your own writing only if the
server's **Assistant: Treat as Others' Writing** is off (turning it off asks you to confirm; the assistant cannot); then
its facts rank with the calendar above mail. Writing pages is a routine tool (`notion-create-pages`, its parent fixed).
Settings from before moved once: the Meeting Notes and To Do databases became two added sources with the same query,
routines that read Notion read those, card-free pages became the evening routine's page tool fixed to those databases,
and the old evening review names the tool. The Notion and Drive servers you had keep "your own pages"; new servers start
as others' writing.

## Settings from the lane
You can change settings by talking ("mute push from midnight to 7", "check mail every 30 minutes"). The assistant
asks with `assistant_settings_set` and the app decides by its registry: changes that do less (fewer wakes, a watch
off, a source removed, quiet hours, routine times) apply at once in your own turn with an Undo chip; changes that do
more, where it writes, its host Mac, turning it off and its own name and style come as a card you apply. Values
outside the app's fixed limits are refused with the limit. A turn woken by outside writing cannot change settings,
and background turns can only post cards. Turning chat settings on or off is only in the window. Every change, from
the window or the lane, is in Change history with Undo; an undo after a later change asks first.

## Limits
**Limits** separates what you set (quiet hours, automatic turns a day up to 200, the shortest repeat of a routine, mail check period, memory range,
digest engine and its cloud limit) from what the app keeps (10 minutes between background turns, sync minimums,
own wakes 10 minutes to 7 days ahead, one turn at a time, the tool table is changed only by you, outside writing is
data and after it even always-allowed tools ask once).
Your own turn may use an account under its floor when no account is above it; automatic turns never do.

## Plans and approved work
A plan displays its action, account, folders and immediate source. On approval choose **read-only** (one answer
in a separate chat with the plan's folders) or **work** (a normal chat with that account, or a TODO on its board run
by the scheduler under the project's own rules and cards). Calendar block proposals are applied through their
existing connectors only after approval. After three unchanged approvals in a row of one routine kind, the assistant
offers once to run that kind without a card in every turn; proposals from outside writing stay cards unless the routine
whose turn made them lists that kind under **Without a card**.

## Tool table
The assistant uses the same tool table as every chat: **Settings → MCP → ⋯ → Tools…** for each server, the Mendeley
sheet, and **illuminati ⋯ → Assistant's Tools…** for the app's own reads and calendar/TODO writes. Each table has one more
column, **Assistant alone** (`Same / Ask / Off`, only ever stricter than the rule), used when a time, a wake or an event
woke the assistant and nobody watches. Every server's **Used by** menu has an **Assistant** line (the same tools whatever
engine runs it). [Allow All] turns only the tools that ask into always allowed (blocked and irreversible ones, and the
assistant column, stay; tools a server adds later start at their defaults); [Defaults] clears the rules and the assistant
column but keeps the Read marks. The gate decides, in order: server off for the assistant or tool blocked → off; alone →
the stricter of rule and column; a grant → allowed; after outside writing (mail, messages, the web, a server marked
**Assistant: Treat as Others' Writing**: every server until you switch it off) anything that is not a read asks.
Ask while you are there is the usual approval card (60 s); ask while alone leaves an **exact-call card** in the lane: the
app runs exactly those values once you approve (Mac or iPhone), wakes the assistant with the result and refuses it after
24 hours. A tool that is off can be asked for with an **access card**: this once, today only (both listed under
Settings → MCP → Allowed for the assistant, cancel there or on the iPhone), or always (the table itself, every chat);
an irreversible tool only once, a blocked one only always. Mendeley's writes stay in member chats.

## Web
The assistant searches (`web_search`) and reads pages (`web_fetch`) by itself; **your turns never show a web card**.
Search goes to SearXNG on this Mac first, else an isolated AI search (only the query is sent; Claude's WebSearch or
Codex's cached search, no shell) that counts against **AI searches per day** (30). Everything is in **Assistant
Settings → Connections → Web**: the web on or off (applies at once), the search mode, AI searches per day, **trusted
sites** (one exact domain per line, case ignored, empty by default) and, for turns alone, separate search and read
switches (on by default, fixed when a turn starts). The built-in `web_search` and `web_fetch` rows in **Settings → MCP
→ illuminati ⋯ → Assistant's Tools…** link here. The web is not a table tool: the rules below decide.

Whether a page opens depends on where its URL came from and on whether the turn has already read **private writing**:
any tool call counts (mail, Gmail, messages, KakaoTalk, transcripts, files, Drive, other chats, older lane, Notion, a
server added later) except the web, the assistant's own tools that write or show its settings, wakes, ledger and facts,
the TODO board, skills and project notes, and what the board already shows (mail headers, the calendar, file names;
their text is still checked out of a clean run's goal). The board is in every turn and does not count as a read.

| URL came from | Your turn, no private read yet | Your turn, after a private read | Turn alone |
|---|---|---|---|
| ① your message (alone: the routine's instructions) | direct | direct | direct |
| ② a SearXNG result of this turn | direct | clean run | direct |
| ③ a trusted site | direct | clean run | clean run if the routine lists `web_research`, else skipped |
| ④ a link inside a page | clean run | clean run | same as ③ |
| ⑤ an address the assistant wrote itself, or one an AI search gave | clean run | clean run | same as ③ |

An AI search's links are a model's writing, and that model read the query the assistant wrote, so they are ⑤ (shown as
sources, opened by a clean run): keep SearXNG running for quick reads. A link found only in a mail or message is not
opened at all (the goal check takes it out, so the clean run refuses it); paste it into your message and it is ①.
① also takes the address with a sentence glued to the end of its path cut off ("…/abc를 읽어줘", "…/abc."; the host is
never cut) and its percent-encoded form.

- **Limits per turn**: your turns 5 direct searches and 6 direct reads; one more search or read goes, as it is, to a
  clean run of its own (it counts toward the 3 clean runs below). Turns alone 3 searches and 3 reads, counted apart;
  past them the call is skipped, even when the routine lists `web_research`. A read of ① or ② follows its redirects
  (the address holds nothing the assistant wrote, so the server picks the next one); a read of ③ has each hop judged
  again (an open redirect on a trusted site could pass on a path the assistant wrote). This Mac's network stays refused
  at every hop; a page gives at most 12,000 characters. URLs must match exactly (a trusted site: the exact host).
- **Search query**: after a private read a query is cut to 120 characters.
- **Turns alone**: only ① and ② open; the rest is skipped unless the routine lists `web_research`. Skipped links show
  as "못 연 링크 n개" under the reply (also in a quiet turn, and when every engine failed) and the chip counts them.
- Below each reply in the Mac and iPhone lanes, the search and read counts expand to source titles and URLs. Every call,
  each redirect hop and every verdict goes to `audit.jsonl`.

A **clean web run** takes what the turn may not open itself and bigger research (`web_research`), at once in your turns
(no card, no daily limit; a turn alone only when its routine lists `web_research`). It is a separate run with only web
search and page reading, given nothing but a goal of at most 600 characters: no name, memory, lane, board or other
tools. Before it goes, the app takes out of the goal what only the private writing that turn read, its prompt (earlier
answers and notes in the lane), the board or facts hold and your own words (lane and routine instructions) do not:
numbers of 4 or more digits (compared as digits, so "4 8 2 9 1 3" and "48-29-13" match 482913), e-mail addresses, phone numbers and runs of 12 or more characters. All of that writing is checked, off the main thread; a turn that read more
than the check takes (2,000,000 characters) starts none. A turn starts at most 3; each runs up to 600 s and 30 web calls,
on the turn's engine first, then other accounts with usage left. The lane shows the whole goal (with "goal에서 n곳 뺌"
when something was taken out) and "조사 중 #n · 취소" while it runs, on the Mac and the iPhone; the result comes back to
the lane as web writing and wakes the assistant, treated as outside writing, to sum it up. Later turns read only that a
result came (and the summary), not the result itself; `assistant_search_lane` still finds it, as outside writing. Each
start, result and cancel goes to `audit.jsonl`.

What is left open:
- The goal check only finds private text copied as it is. An assistant that rewrites a secret in other words (spells a
  number out, paraphrases a sentence) gets it into the goal. The lane shows the whole goal as the run starts, not before:
  you can cancel it, not stop it from going out.
- DNS rebinding: `LocalWeb` checks a name before the request and where it really connected after; a name that changes to
  this Mac's network in between gets its answer dropped, but the GET was already sent. Follow-up: connect to the
  checked address itself.
- An assistant turn may run 300 s whether or not it uses the web (it is not known before the turn starts).
- Which search result it opens directly can leak a few bits (which of the results it picked) with each read; the 6
  reads a turn (3 alone) bound this. A search query after a private read can carry up to 120 characters.

## Macs and iPhone
Open the iPhone page from the host Mac to read and reply in the lane, see the board, decide plans and settings cards,
and undo chips. To switch Macs, turn on Mac sync and choose a host in the window (or ask in the lane: a card). Another
Mac shows the host's settings and memory read only. The app writes the host record and a conversation snapshot
(facts and board included) in the sync folder.

The lane saves locally under the app's `assistant/` data folder. You can forget the local text of a message from
its menu; ledger entries and facts made from it go too (settings it changed stay, as state). Copies already sent to
an engine, external app or previously synced device may remain.
