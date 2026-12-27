# Modules: one Swift module per part, checked by promise → user → test

The app is one Swift program built from `app/macos/*.swift`: in it, every file can use every other file's
`internal` names, so a folder alone draws no line. A part in `app/modules/<Name>/` is its own Swift module:
it builds alone, and the app sees only its `public` names. Nine modules (2026-11-11 to 2026-11-13): `AILocalization`,
`AIAccounts`, `AISpaces`, `AIRuntime`, `AIWorkspace`, `AIProjects`, `AIChatRecords` (T4), `AIChat`, `AIIntegrations`.
Size (2026-11-15; count: `git ls-files 'app/*.swift' | xargs wc -l`, 85 files): 33,333 lines; AIChat 13,846 (41.5%),
AIChatRecords 465, App (`app/macos`, 18 files, the files S3 counts) 7,402, of them Settings.swift 2,351.
This file: **Rules** (how to keep the lines) → **Module map** (owners, graph, promises, public names and why). Dated
measurements and step records (A, M, T4, the falsification tables) are in `docs/modules-history.md`.

## Rules
Principle: the rules are short; what must hold is checked by a machine. AGENTS.md "Module rules" is the short form
every AI gets with each project answer; this section adds the reasons and the checks.

### Where new code goes
1. The module that owns the work (the map below). Shared logic goes to the lowest module that owns its idea, never to a
   new "Core"/"Common" module: a common module becomes everyone's dependency and everything drifts into it.
2. App (`app/macos`), only for screens, settings, app start and connecting modules (`tools/app_files.txt` gives each
   App file's reason).
3. Neither fits, or the owner would need a new dependency: stop and ask the user (a graph change).

Examples:
- *Usage readings for a new AI service*: reading the numbers is `AIRuntime` (usage readers sit there; its contract and the
  promise rows' tests run); the menu card showing them is App (`MenuCards.swift`); the account entry is `AIAccounts`.
- *A tool that reads a new outside service (say a calendar)*: the sign-in and requests are `AIIntegrations` (injectable
  network and Keychain, like `RemoteMCP`); the App offers it as a tool in `ToolHub.swift` (like `ExternalMCPTools.swift`), because
  Integrations has no tool provider and only the App imports it.
- *A new field on a TODO and its badge on the board*: the field and its save format are `AIProjects` (`Todo.swift`; run
  `projects_contract` and the `TodoItem` row's tests, update `docs/api/AIProjects.txt`); the badge is App (`TodoBoard.swift`)
  or, inside a chat's TODO card, `AIChat`. Projects never names a chat type: a chat-side need goes through `TodoChats`.

### Never, and what needs the user's approval
Never: a dependency outside `tools/module_graph.txt`; logic in an `extension` of another module's type (the old
`extension Discussion` sprawl); a Core/Common module; bulk `public` (each public name gets its reason in the map below);
splitting AutoGuard; `@testable import` in app files or contract tests; `git commit --no-verify`.
User approval: graph changes, a new module, removing or merging modules, changing a guard device (G7).
A failing check means the code changes, not the check. If a check must change, write why here and tell the user.

### Guards (`tools/check_modules.sh`; fast = no compiler, pre-commit hook and run_mode2 stage 1; slow = run_mode2 stage 2)
| Check | What it does | Prevents |
|---|---|---|
| G1 graph (fast) | each `dependencies` file and each actual import stays inside `tools/module_graph.txt`; reverse edges, unused or repeated declarations and cycles fail (`check_module_dependencies.py`, from step A, now reads the graph file) | a one-line detour through `dependencies` |
| G2 required files (fast) | every module folder has `dependencies` (empty = none), `boundary`, `tools/tests/<name>_contract.swift` (AIFoo → foo) and `docs/api/<Name>.txt`; a contract with no module fails. run_mode2 finds contracts and boundaries from the module folders (no hand list) | a module without contract or boundary; dropping one from a list |
| G3 App files (fast) | every `app/macos/*.swift` is in `tools/app_files.txt` with a reason | new features piling into the App |
| G4 outside extensions (fast, **warning**) | an `extension` of a type another module declares `public`, outside that module, unless listed in `tools/module_extensions.txt` with a reason | logic scattered over other modules' types |
| G5 `@testable` (fast) | none in `app/macos` or `*_contract.swift` (comments and strings ignored) | app files using insides through the test build's `-enable-testing` |
| G6 documents (fast) | the backticked `AI…` names in AGENTS.md "Module rules" and the `### AI…` sections under "Module map" here equal the module folders; that section ≤ 2,000 characters; AGENTS.md + CLAUDE.md ≤ 25,000 (the app passes 30,000, AGENTS.md first); `tools/test_map.txt` has a line per module, real test names only, and every test a module's rows below name (`tools/affected_tests.py`, guarded too) | stale rule documents; a selective run that skips a named test |
| G7 guard hashes (fast) | sha256 of the guard files and run_mode2's `# >>> module checks` blocks (exactly two) against `tools/module_guard.sha256`; update with `zsh tools/check_modules.sh guard` | quietly weakening a guard: the change shows in the same commit |
| G8 direct model access (fast, **fail** on locked scopes; open scopes warn) | counts references to model types, provider constants and `Illuminati` members except `id` and `name` by scope and Swift file (`tools/model_access.txt`), with a total. Like G5, ignores comments and strings including interpolation (check `\(...)` by hand). Rows marked `fail` fail on any match: AIChat, AIProjects, AIWorkspace, AIChatRecords, AssistantApp and ToolHub since B9 (2026-12-25), AIEye since C6 (2026-12-26). Every scope is locked now; a row without `fail` would only warn | direct dependencies going unnoticed during the ModelHub migration; a scope already moved to ModelHub sliding back |
| S1 API snapshots (slow) | each module's public declarations (`swift-symbolgraph-extract`, public and open, no synthesized members, sorted text) equal `docs/api/<Name>.txt`; update with `zsh tools/check_modules.sh snapshot` | bulk `public` slipping by unseen |
| S2 boundaries (slow) | each `boundary` line (`code<TAB>name[<TAB>hidden]`) compiled outside the module must fail with exactly the "inaccessible due to 'internal'" (or, hidden, "cannot find … in scope" for a type that exists inside) error and no other | boundary checks that pass for another reason |
| S3 sizes (fast and slow, no compiler) | every `app/macos/*.swift` and `app/modules/*/*.swift` ≤ 1,500 lines, every module ≤ 25% of all module lines (`tools/size_limits.txt`, a reason per line); a file or module already over keeps its size of 2026-12-22 as a ceiling that only goes down; over a cap or ceiling **fails**. `python3 tools/check_modules.py sizes` lists them; after code shrinks (S3 warns) `sizes --lower` lowers the ceilings and its own hash line; a higher ceiling, a new exception or a cap is a guard change (hashed, G7) | one file or module becoming where everything goes; a size warning nobody acts on |

G4 stays a warning (T5, 2026-11-13). It becomes a failure (a guard change: the user approves) only when all hold, not after
a time or a number of commits: (1) no false hit on correct code: a full `check_modules.sh` run warns 0 times, and an
extension of a module's own type inside it, of an Apple type, or of a type no module declares public gives no warning;
(2) no missed case among the supported ones: a copy test of each (`extension <OtherModuleType>` in an App file and in another
module, `extension AIChat.Discussion` with the module name, a nested `extension Type.Inner`, with `public`/`private` and a
plain `@attribute`) warns; (3) `tools/module_extensions.txt` still has its 17 lines, none added to make it pass; (4) the
limits are written here. Known limits (not caught, regex not a parser): an attribute with arguments before `extension`
(`@available(...) extension X`), a constrained extension of a standard type (`extension Array where Element == X`), types
declared public only inside an extension or a nested type, `tools/tests/` files and folders below a module's top level.

Hooks: `.githooks/pre-commit` (fast) and `.githooks/pre-push` (`run_mode2.sh --modules`: stages 1-2), installed by
`zsh tools/setup_dev.sh` (`core.hooksPath`, never overwriting another value); run_mode2 warns when they are missing.
They are a convenience, not enforcement: the app's own Git commands run with `core.hooksPath=/dev/null` (ProjectWork,
on purpose: a repository's hooks never run inside the app), so the same checks run again in run_mode2. Real enforcement
would be CI, which the user decides (public repository).
New module: `zsh tools/new_module.sh <Name> <deps...>` makes the folder, `dependencies`, `boundary`, a contract stub,
an empty snapshot and the map entry to fill; it prints, but does not make, the graph and guard lines (approval).
Hidden coupling (globals, notifications, shared files; D11) is not a graph matter: the promise rows and app-path tests
below cover it.

### Exceptions (each with its reason; the full list)
- G4: 17 existing extensions in `tools/module_extensions.txt` (3 App tool providers for Integrations types, the App's run
  policy on `RunConditions`/`GeminiLinks`, Login's Ollama installer, a menu display helper, and 10 inside modules: display
  colors/titles, the TODO seam, one-field helpers, the chat's picture and routing helpers). The file is guarded (G7).
- G1: `AIIntegrations` → `AIRuntime` is interface-only (`AIRuntime*` in the graph): Swift must see a module a
  dependency's public interface names.
- G1: `AIModels*` on every module above AIRuntime (2026-12-22): a non-resilient module's imports must be loadable by its
  users, so they declare it without importing it (an `internal import` in AIRuntime did not remove the need).
- S2: `AILocalization` has no internal name (only `L()` and `AppLanguage`, all public): its boundary file says `# none:`.
- G2: `AILocalization` had no contract test; step M added `localization_contract.swift` rather than an exception.

## Module map

### AIAssistant (`app/modules/AIAssistant/`)

Owns one persistent conversation, its persona and memory, wake scheduling, and approval plans. The app supplies account
usage, the isolated CLI launch, notifications, and Mac and phone screens.

| Promise | Users | Contract check | App-path test |
| --- | --- | --- | --- |
| The assistant is off until enabled. Only its dedicated turns receive assistant tools and a plan requires explicit approval. | App | assistant_contract | Full test |
| Identity and memory survive changing engines and hand-overs between Macs. The conversation, schedules and approval history are stored under the assistant folder. | App | assistant_contract | Full test |
| Fixed limits live in `AssistantLimits` only. The lane changes settings only through the registry (`AssistantSettingKey`): a-grade at once with an undo in the user's own turn, everything else a card; outside writing, workers and the digest never change settings; every change is logged and undoable. | App | assistant_contract | Full test |
| Routines and added sources are the user's lists (`AssistantRoutine`, `AssistantFeed` in the settings): a routine runs at a time, every N minutes inside its hours (never more often than the user's minimum), or on a change; one that skips when nothing is new takes no turn; its instructions are the user's words and its sources' new lines are outside data; the night pass is always there and on (only its time and name change); the tools a routine lists run without a card in its own turns only (approving it switches a newly listed tool that was off on as ask; an irreversible one still asks and stays off); adding or doing more is a card, less is at once with an undo; an added source is one read tool of a server the assistant sees, called with fixed arguments. | App | assistant_contract | Full test |
| A turn whose engine is used up, signed out or cannot run goes to the next engine in the user's order at once (the user's and the background's); any other failure at most `errorHandoffs` times per turn, the next engine reading the error and the tools already called first; a signed-out engine is reported (`loginLost`) and skipped while `signedOut` says so; the answer carries who took it over (`LaneMessage.handoff`). Engines the user switches off (`enginesOff`) keep their place but never answer; the order and the switches change while the assistant is off, never on another Mac's copy. | App | assistant_contract | Full test |
| The app reads the TODOs and the added sources (an outside server's read tool, AI Face's calendar or mail among them) with fixed queries; a tool-less digest turns changes into marked facts and wakes a change routine only when it says so or a line has one of that routine's words; the user's own facts outrank everything else; a new progress or status line replaces the current one on its subject (never a higher rank), decisions, people, events and deadlines close only by an explicit supersedes, and an unknown supersedes id keeps the new fact. | App | assistant_contract | Full test |

Public API: `AssistantCenter` drives the screens and accepts app callbacks, `AssistantStore` owns persistent
state, `AssistantTools` and `AssistantPolicy` connect to the tool gateway. `AssistantTurn`, `AssistantTrigger`,
`AssistantProfile`, `AssistantFailure`, `AssistantOwner`, `AssistantSettings`, `AssistantPersona`, `LaneMessage`,
`LedgerItem`, `AssistantWake` and `AssistantPlan` carry values across those boundaries; `AssistantRoutine`, `AssistantFeed` and
`AssistantSource` (`todo` or `feed-<id>`) are the rows the settings window and the iPhone edit, and `AssistantSources.feedItems`
(an added source) turns an answer into lines for the App's reader. AI Face is an outside server like any other (2026-12, docs/AI_FACE.md):
its reads are added sources of the `ai-face` server; `AssistantSettings.movingFace(server:)` moves the old built-in calendar, mail,
iMessage and KakaoTalk reads and routines' bare AI Face tool names there once, and `AssistantSettings.faceTools` (the names the app
offered as its own before) lets the App move their "@app" solo column to the server (`ExternalMCP.moveSolo`) and today's grants
(`AssistantStore.moveGrants(_:to:)`).
`AssistantPolicy.appRead`/`appTool`/`appReadNames` are the app's own reads and TODO writes. `AssistantFiles` exposes only approved file reads.
`AssistantPolicy.webTools` identifies the web tools at the gateway, and `decide` takes the tool name and the fetch verdict so only a direct fetch passes the table gate.
`SeenURLs` and its `source(of:)` result (`URLSource`) let the gateway supply and check literal URL provenance. `fetchVerdict` and
`searchVerdict` return a `WebVerdict` for direct work, clean execution, or skipping the call. `searchQuery` caps a query after a private read.
`AssistantContext` assembles stateless prompts and exposes the quiet response convention for tests.
Engine hand-off and list (2026-12-11): `AssistantCenter.signedOut`/`loginLost` let the App say which accounts need a sign-in and
hear of a failed one (the usage readings live in the App); `FailureKind`, `failureKind(_:)`, `engineSignedOut(_:)` and `errorHandoffs` are the rule the
contract checks; `allEngines(_:)` (off ones included), `enginesEditable`, `moveEngine`, `setEngine` and `engineRows` are what the
settings window and the iPhone page edit and show; `shownValue(_:_:)` shows an engine list by name; `LaneMessage.handoff` and
`AssistantSettings.enginesOff`/`isOff(_:)` carry the line and the switches.
`AssistantCenter.todoBoard` lets the app resolve a TODO board's id when a plan is proposed (a renamed board never takes approved work);
`AssistantCenter.forwarded` and `send(_:pictures:device:delivered:)` report when the host Mac received words (and pictures) written on another Mac;
pictures (2026-12-07): `LaneMessage.pictures`/`pictureIDs` name a user message's pictures, `AssistantStore.addPicture`, `pictureURL` and
`removePictures` keep them shrunk under the assistant folder, `AssistantCenter.pictureURL` finds one for the screens (this Mac's file or the
synced copy), `AssistantTurn.images` hands them to the engine, `AssistantLimits.pictures`/`pictureEdge` are the fixed limits, and
`remoteAction(_:text:pictures:device:)` takes the iPhone's and another Mac's pictures;
`AssistantOwner.from` names the Mac that handed the assistant over, so the new host waits for its copy; `AssistantPlan.board` is that fixed id.
`ChatApp.Screens` embeds the assistant UI, `Discussion.hasWorkSlot` checks ordinary chat capacity, and
`RemoteDevice` exposes the host name and existing authenticated phone connection for message forwarding.
v2 (memory and settings): `AssistantLimits` is public so the settings window lists the same fixed values the loop enforces.
`AssistantSettingKey`, `AssistantSettingValue` and `AssistantSettingChange` let the window name keys and show the change history the
chat tools write; `AssistantCenter.undoSetting`, `UndoResult`, `settingHistory`, `chipUndone` and `settingsCardLines` serve its undo
buttons and cards. `LaneChip` is the undo line under an answer. `AssistantFact`, `AssistantBoard`, `SourceItem`, `SourceSnapshot`,
`SourceChange`, `AssistantSource` and `AssistantDigest` are the memory the App's readers fill (`readSource`, `runDigest`,
`hasLocalModel`) and the window shows (`board`, `syncing`, `syncNow`, `refreshBoard`, `editFact`, `forgetFact`, `memoryChanged`);
the digest's parse and apply are public so the contract checks that malformed or secret-bearing output changes nothing.
`AssistantPlan.Access`, `access`, `auto` and `routineKind` carry the approval choice (read-only answer or real work) and the
automation the user agreed to; `AssistantCenter.macs` lists Macs the chat may propose as host; `AssistantProfile.digest` has no tools.
Tool table (2026-12-07): `AssistantDecision`, `AssistantToolRule` and `AssistantPolicy.decide` are the one decision the App's
gate makes for every tool that is not the assistant's own (`allows` now covers only those); `appReads`/`appWrites` name the
app's own tools it may get, `serverOutside` lets the App say which outside servers bring someone else's writing.
Routine tools (2026-12-07): `AssistantRoutine.tools`/`toolList`/`toolsMax` and `decide(_:present:outside:granted:routine:)` let the tools
the routine that woke a turn lists run without a card; the App's gate reads them with `AssistantCenter.routineTools(for:)`,
gives the table's rule through `AssistantCenter.toolRule`, the editor shows `routineToolNote` (why a listed tool would still ask), and
`openRoutineTools` with `AssistantCenter.openTool` switch a newly approved tool that was off on as ask.
Routine tool options (2026-12-07, assistant update A): `AssistantToolOption` (`trusted`, `fixed`, `fixedText`, `choices`,
`allows`, `isEmpty`) and `AssistantRoutine.toolOptions`/`option`/`setOption`/`pruneOptions` keep what the user set on one listed
tool in the editor (never the assistant's tools): an Always allow tick on a destructive tool, kept with the tool's identity
(`AssistantCenter.toolIdentity`, the App's `ExternalMCP.route(_:).identity`) so a changed server tool asks again
(`routineTrusts`), and fixed arguments a card-free call must match; `routine(for:)` gives the gate the turn's routine as one copy (its tools and their options; `routineOption(_:for:)` for one),
`decide(...:trusted:)` lets a ticked one run in its routine's turns, `stricter` makes an off-the-fixed call ask at least, and
`routineToolTrustable`/`routineToolNote(_:opens:option:)` drive the editor's checkbox and notes.
Source states and Notion (2026-12-07, assistant update B, C): `AssistantSourceState` (`isReady`, `why`) and
`AssistantStore.sourceState`/`notReady` let the App say a source cannot be read now (an added source's server gone or off):
the sync skips it without a failure, the board and the turn mark its old lines. `outside(in:)` makes an added source follow its server's "others' writing" mark (`serverOutside`),
which also sets its facts' rank and taint. `AssistantFeed.fields` and `feedItems(_:feed:ignore:fields:)` pick the fields a line
shows. `AssistantSettings.movingNotion(server:)` reads the Notion targets from before (built in, now gone) once into added sources
and routine tools, public so the App runs it at start with the saved server's name and the contract checks it.
`AssistantPlan.Mode.tool` (an exact call, run by the App's `startPlan` and refused after `AssistantCenter.toolCardLife`) and
`.access` (a request for a tool that is off) are the two new cards; `proposeToolCall` makes the first from the gate, and
`approve(_:access:grant:automatic:)` takes the access card's choice. `AssistantGrant` (`Scope`, `title`), `AssistantStore.grants`/
`liveGrants`, `AssistantCenter.hasGrant`/`useGrant`/`shownGrants`/`cancelGrant` keep and show what was allowed for one call or today;
`requestable`, `accessInfo` and `grantAlways` are the App's answers from the table (what it may ask for, irreversible or blocked,
"always" applied to the table itself).
`AssistantCenter.shownSettings`, `shownRules` and `shownWakesToday` give another Mac's window the host's values (read only there);
`AssistantCenter.userMemory` takes the turn's text, so the App gives the user's saved facts that match it first
(`MemoryStore.assistantRule`, 2026-12-05) instead of the oldest ones.
`AssistantFact.topic` is the one subject key (case and spacing ignored) that `addFact` uses to replace a topic's current line by
itself; `addFact(keepUserWord:)` lets the tool gateway keep the user's word open in background or outside-steered turns;
`AssistantStore.disagreements` lists current facts that disagree (what a higher rank kept open) for the night turn, public so the
contract checks that a protected user fact reaches it (2026-12-06).
`AssistantPolicy.readsOutside` is the one list of reads that bring someone else's writing (mail, messages, chats, files, web,
outside MCP); `AssistantCenter.noteToolCall` lets the tool gateway report each call so only those taint the turn, not the calendar,
TODOs or skills; public so the contract checks both. `assistant_fact_add(from_user:)` marks the user's word (rank 3); the
assistant's own inference is rank 0 (2026-12-06).
`AssistantCenter.webLedger(for:)` provides the app's web gate with a snapshot of the current turn's `WebLedger`.
Its `seenURLs` passes the original user-message and search-result URLs and the user's exact trusted hosts to fetch policy. `solo`, `privateRead`,
`searchCount` and `fetchCount` supply the turn's policy state. `recordWebSearchResults` accepts the backend's structured
results; `fromIndex: false` (an AI search, whose addresses a model wrote) lists them as sources only, never as ② (2026-12-16). It and `recordWebFetchSource` collect title/URL pairs in `sources` for display, and `recordSkippedWebURL`
collects unopened links in `skippedURLs` for solo turns. The ledger follows engine hand-offs and expires with the turn.
비서 웹 4/8 (2026-12-16): `AssistantSettings.webSearch`/`webSearchMode` (auto, searxng, ai) and `webAISearchDaily`/
`aiSearchesPerDay` (default 30, range `AssistantLimits.webAISearchDaily`) are the app's search backend choice and the isolated
AI search's daily limit (setting keys `web_search`, `web_ai_search_daily`).
비서 웹 5/8 (2026-12-16): `AssistantSettings.soloWebSearch`/`soloSearches` and `soloWebFetch`/`soloFetches` (default on,
setting keys `solo_web_search`, `solo_web_fetch`) are the user's switches for turns nobody watches; the turn's
`WebLedger.soloSearch`/`soloFetch` give the turn's initial values to the App's web gate. `AssistantLimits.turnSeconds` (300) is
the assistant run's timeout the App passes to `Answerer.ask`, public so the contract checks it.
비서 웹 6/8: `LaneMessage.web` holds the optional `LaneWebActivity` for the lane and its synced copy. Its counts, source titles
and URLs (`Source`) and skipped count and preview also go through `remote` for iPhone. `webResearchRunning` exposes the
clean-run status to both screens. In Assistant Settings → Connections, `webEnabled`/`usesWeb` sets the master switch
(`WebLedger.enabled` for the App's gate) and `webTrustedSites`/`trustedWebSites` stores the user's exact domains
(keys `web_enabled`, `web_trusted_sites`, editable in the window).
비서 웹 7/8 (2026-12-16): the clean web run. `AssistantPlan.Access.research` marks its plan (never a card choice; `approve`
refuses it) and `AssistantProfile.research` its ToolHub session (web_search and web_fetch only). `AssistantGoal.check` (with
`Checked`, `cut`) is the pure goal check (600 characters, `AssistantLimits.researchGoalChars`; what only this turn's private
reads, the board, facts or open loops hold goes unless the user's lane words have it), public so the contract checks it.
`AssistantCenter.startResearch(_:lead:from:keep:)` and `ResearchStart` are what the App's web gate calls for web_research and a
`.clean` verdict; `runResearch`/`stopResearch` are the App's launcher (accounts in the turn's order, `researchSeconds`,
`researchCalls`) and its cancel. `researchRuns`/`AssistantResearchRun`, `cancelResearch` and `LaneMessage.research`
(`LaneResearch`: number, places taken out) feed the "조사 중 #n · 취소" and "goal에서 n곳 뺌" chips on Mac and iPhone.
`recordWebText` gives the check the web text a turn saw (it clears phrases only, never numbers or addresses).
`AssistantStore.takeAISearch(limit:now:)` reads and counts one AI search in one step (`Budget.aiSearches`, reset each day), and
`AssistantCenter.searchAccounts(for:)` gives the turn's engine first, then its other engines with usage left (pick()'s floor
rule), so the App's ToolHub, which runs the search, never needs the turn's private state.
`AssistantFact.checked`, `recheckAt` and `fromOutside`, `AssistantStore.dueFacts`/`markChecked` and `AssistantContext.nightCheck` give
progress (30 days) and status (14 days) a check date: the night turn closes stale lines from mail, digests, Notion or the calendar and
asks one morning question about the user's own; public so the contract checks the split. `AssistantForgotten`,
`AssistantStore.forgetFact`/`forgotten`/`restoreFact`/`eraseForgotten`/`pruneForgotten` and `AssistantCenter.forgottenFacts`/
`undoForget`/`eraseForgotten` keep the window's 잊기 in `facts-history.jsonl` for a 30-day Undo (2026-12-06).
`AssistantStore.Mirror.forgotten` (2026-12-06, assistant memory 4/4): the hand-over copy carries that Undo list and the taking Mac
replaces its own with it, so a fact one Mac forgot cannot come back from another Mac's older list; public like the copy's other
parts. `nightCheck`'s `disputes` are the disagreement the morning question is about: its lines and the user's stale line count as
asked only after the morning brief put the question in the lane, and an asked disagreement waits 7 days
(`AssistantLimits.disputeAgain`, public with the other limits).
`AssistantCenter.proposeUserFact`, `skills` and `readSkill` (2026-12-06, memory plan 3-5, 3-6): the App queues a lasting fact about
the user from `assistant_user_fact_propose` in AIChat's candidate inbox for the knowledge review (the assistant never writes the
user's facts) and gives the enabled global skills for the prompt's `[Skills]` list and `skill_read`; the module imports no AIChat.
`AssistantPolicy.allows(_:profile:notion:outside:)` and `AssistantCenter.outsideInput(for:)` (2026-12-06, assistant memory 3/4):
the tool gateway's list leaves out `assistant_user_fact_propose` once the turn read outside writing, and the tool refuses a call
with the reason; `proposeUserFact` passes `outside`, and AIChat keeps such a candidate (`KnowledgeCandidate.tainted`) out of the
review meeting and gives it to the user's Inbox only (`KnowledgeReview.holdTainted`).
`AssistantRun` and `AssistantCenter.liveRun`/`recentRuns`/`activityVersion`/`runs(day:)`/`run(_:day:)`/`runPrompt`/`runDays`/
`runFor(message:)`/`loadRecentRuns`/`clearActivity`/`flips`/`recordTool`/`remoteActivity`/`remoteRunDetail`/`remoteRun`, and
`AssistantSettings.activityLog`/`logsActivity` (2026-12-06, 활동): one record per turn and digest in `runs/<day>/<id>.json` (0600,
30 days, the prompt beside it), so the Mac's activity panel and the iPhone's sheet show why it woke, what it read, each tool
call's input and result and the final text, quiet ones too; the tool gateway reports calls through `recordTool`; only the
window switches the log off (it is not a chat setting key). Kept on the Mac that ran it, like the audit.
`AssistantCenter.recordHeld` and `AssistantRun.held`/`outsideHeld` (2026-12-16): the gateway reports a call it answered with a
card or a refusal, so the activity row (Mac and iPhone) marks ⚠ only when outside writing made a card or held a call, not every
quiet mail wake.


### Module map and dependency graph

The map below is the final ownership; step reports are in `docs/modules-history.md`.



| Part | Owns | Direct module dependencies |
|---|---|---|
| AIAccounts | accounts, paths, save format, test-home isolation | none |
| AILocalization | L(), AppLanguage | none |
| AISpaces | Space storage, versions, checks, isolated WebView | AIAccounts, AILocalization |
| AIModels | the local model list, roles (which model a feature uses), uses, models.json, ModelHub's value types; data only | AIAccounts, AILocalization |
| AIRuntime | ModelHub (the one way chat, Eye and pictures reach a model), CLI execution (`CLI*`·`Cloud*`), local models (`Local*`), Stop, sessions, streams, usage | AIAccounts, AILocalization, AIModels |
| AIWorkspace | folder permissions, documents bridge, backup/Undo, whole AutoGuard, tool types, disk sizes | AIAccounts, AILocalization, AIRuntime |
| AIProjects | Git work, repository locks, approvals, TODO storage/scheduling, project info/creation; Git/Plan/Task/TodoAdd/ProjectMaker providers | AIAccounts, AILocalization, AIRuntime, AIWorkspace |
| AIChatRecords | chat record values (pictures, documents, sync origins…), the chats/ path, dropped files, collab log, disk report; no providers; knows no Discussion | AIAccounts, AILocalization, AIRuntime, AIWorkspace |
| AIChat | chat records/state/storage, routing, meetings/reviews, ask_ai, attachments, DeviceSync, chat/Space views; Peer/Convene/Delegate/Chat/Memory/Storage/Skill providers | AIAccounts, AILocalization, AIRuntime, AIWorkspace, AIProjects, AISpaces, AIChatRecords |
| AIIntegrations | external MCP connections and their sign-in (AI Face is one the user adds), Codex's MCP switch; no providers | AIAccounts, AILocalization, AIRuntime (interface only), AIWorkspace |
| AIEye | Eye's controller, goal loop, hands, ears, screen, marks, prompt and bench, the models window's Eye check, Mac control (MacControl, MacElements); no providers | AIAccounts, AILocalization, AIModels, AIRuntime |
| AIRemote | the iPhone page and its 127.0.0.1 server (key check, HTTP parsing); knows no chat | AILocalization |
| AIAssistant | assistant identity, lane, wake schedule, and scoped tool policy | AIAccounts, AILocalization, AIWorkspace, AIRuntime (interface only) |
| App (app/macos) | startup, menu/settings, screens, update/login, wiring and explicit provider list; ExternalMCP conformance | all thirteen modules, each imported directly by the files that use it |

Arrows mean imports, from caller to dependency (all direct edges are in the table):

```text
App            -> all thirteen modules directly
AIChat         -> AIChatRecords, AIProjects, AISpaces, AIWorkspace, AIRuntime, AIAccounts, AILocalization
AIChatRecords  -> AIWorkspace, AIRuntime, AIAccounts, AILocalization
AIProjects     -> AIWorkspace, AIRuntime, AIAccounts, AILocalization
AIIntegrations -> AIWorkspace, AIRuntime, AIAccounts, AILocalization
AIEye          -> AIRuntime, AIModels, AIAccounts, AILocalization
AIAssistant    -> AIWorkspace, AIAccounts, AILocalization, AIRuntime (interface only)
AIWorkspace    -> AIRuntime, AIAccounts, AILocalization
AIRuntime      -> AIModels, AIAccounts, AILocalization
AIModels       -> AIAccounts, AILocalization
AISpaces       -> AIAccounts, AILocalization
AIRemote       -> AILocalization
AIAccounts     -> {}
AILocalization -> {}
```

No feature module imports AIIntegrations or AIEye. Projects imports no Chat; Runtime imports no Workspace.
Every module that imports AIRuntime declares `AIModels*` (interface only), or plain `AIModels` when it imports it too
(AIEye): Swift loads a dependency's imports too.
`tools/check_module_dependencies.py` compares each module's dependencies and real imports with this fixed direction
map before compilation. It rejects undeclared imports, forbidden declarations even if they would compile, unknown
modules, duplicate or unused declarations and cycles. Missing dependencies means an empty list. AIIntegrations'
AIRuntime declaration is the explicit public-interface-only exception. System framework imports are outside this map.
Nested comments and ordinary/raw/multiline strings are masked; this is not a full Swift parser (nested interpolation
quotes are a known limit). The independent compiler visibility checks remain in run_mode2. Tests may import module
internals; app code may not use @testable (the existing stage-1 check).

### App tool composition and exposure

App passes `{ ToolHub.appProviders }` into ToolHub. The closure reads the explicit list again so a provider replaced
in an isolated test is seen. The list is never dynamically registered or sorted (Google Drive, second until
2026-11-25, was removed):

1. GitLink
2. PlanLink
3. GoalLink (2026-12-21: goal_set, goal_update, a project chat's goal checklist; only for the live attempt of a project turn, like PlanLink)
4. PeerLink
5. ConveneLink
6. DelegateLink (sub-room P2: delegate_*, git_merge_sub, sub_report, sub_blocked; left out for consulted AIs like Peer and Convene)
7. ChatLink
8. MemoryLink
9. ProjectMakerLink
10. TaskLink
11. TodoAddLink
12. StorageLink
13. PictureLink (show_image, 2026-12-01: an answering AI shows an image file from its folders; not for consulted AIs)
14. ExternalMCP
15. MendeleyTools
16. SkillLink
17. AskLink (2026-12-04: ask_user and run_outside_sandbox, the approval card for any answering AI; left out for consulted AIs)
18. JobLink (2026-12-04: job_start, job_status, job_stop, long commands the app keeps running after the answer; left out for consulted AIs)

`shared` alone connects ProjectWork.revokeTools; a fixture hub cannot overwrite that hook.
The clock defaults to Date(); tests inject time without waiting two hours. `available(context:)` holds the
unchanged origin selection so its identities can be checked independently of providers' own permission gates.
Fixture hubs pass listenOnRegister: false and assert no socket file was created; the production default still listens.
These are app-internal seams: no new module or public symbol.

| Promise | Consumer | Check |
|---|---|---|
| The exact 16 singleton identities and order | ToolHub.shared | run_mode2 stage 1 exact source list; testToolHub identity |
| Tool listing preserves provider order and duplicate names; call uses the first active provider that lists the name in that context | CLI bridge | testToolHub duplicate fixtures, inactive/context-hidden list and call; baseline + A1/A2/A3 mutants |
| member keeps the list; side has Peer and SkillLink; consulted excludes Peer, Convene and Delegate, before providers' own gates; a message without a session is refused (the old face socket is gone) | workspace bridge, ask_ai, meetings | testToolHub exact selected identities and side/sessionless call refusals, A4 mutant; testAskAI, testMeetingTool, testChatThroughCLI |
| Unknown/expired sessions cannot list or call; project revocation removes only that project's sessions; unknown operations/names fail | all CLI calls, project turn end | testToolHub, injected-clock expiry, A5 mutant; testProjectHandoff |
| Slow names are limited to tools actually exposed | workspace_mcp.py | testExternalMCP (nonempty exposed fake-server slow names); an excluded-slow-name negative case is not covered |
| Each module follows its declared imports and allowed direction | every module/app build in run_mode2 | check_module_dependencies.py, DependencyRules temporary-tree falsifications, build_modules.sh visibility and cycle checks |
| No trial behavior survives in the app sources | main | validate_app_modules.py app-source SHA256 comparison, return to main after local trial snapshots |

### App code reviewed for later moves (list only; A moves none)

| Candidate | Possible owner | Boundary to preserve |
|---|---|---|
| GitBranches.swift: parsing Git output, branch/version/distance report | AIProjects | inject Git runner; ProjectInfoView and its presentation stay App |
| LocalModels.swift: LocalModelStore refresh/pull/cancel/delete state | AIRuntime behind a narrow view model | remove AppModel coupling first; opening NSWorkspace and the window stay App |
| Settings.swift: pure default-chat-rule migration and account/model choice transformations | split by AIChat/AIAccounts/AIRuntime ownership | preserve UserDefaults keys, per-instance test settings and the App's ChatSettings conformance |

App cleanup (Settings.swift 2,351 lines and the rest of `app/macos`, 7,402 lines on 2026-11-15, counted as in the size
line above) is outside the modules follow-up (T5). The old S3 warned only above `# baseline-lines` (7,054) in
`tools/app_files.txt` and was about 3× over (22,080) when it was replaced on 2026-12-22: the App total is no longer
limited, its files are. Settings.swift (3,506) and EyeApp.swift (2,248) have ceilings; AIChat's share 37.6 % (its split
candidates are NO-GO: `docs/aichat-split-measure.md`).

Startup, ToolHub, ChatLinksApp/ChatScreensApp, RunConditions.app, settings/windows/menu, notifications, login and
updater remain App composition or platform work. Gemini allowWeb in RunConditionsApp still expresses App policy;
A does not relocate it or alter AutoGuard, permissions, signing, install or release files.


### How a module is built and used
- `zsh tools/build_modules.sh <out> [swiftc options]` builds every `app/modules/<Name>/` alone into
  `<out>/<Name>.swiftmodule` + `<out>/lib<Name>.a` (static: nothing new in the app bundle, signing unchanged).
- A module may use only the modules named in its `dependencies` file (one per line; an empty file: none), and only
  edges allowed by `tools/module_graph.txt` (G1). They are built
  first, and the compiler sees only theirs, so an import of any other module fails the build. Now
  `AISpaces` → `AIAccounts`, `AILocalization`; `AIModels` → `AIAccounts`, `AILocalization`; `AIRuntime` → `AIAccounts`, `AILocalization`, `AIModels`; `AIWorkspace` → `AIAccounts`,
  `AILocalization`, `AIRuntime`; `AIProjects` → `AIAccounts`, `AILocalization`, `AIRuntime`, `AIWorkspace`; `AIChatRecords` → `AIAccounts`, `AILocalization`, `AIRuntime`, `AIWorkspace`; `AIChat` → those five, `AISpaces` and `AIChatRecords` (Chat uses
  Projects, never the other way: Projects names no chat type since P0); `AIIntegrations` → `AIAccounts`, `AILocalization`,
  `AIRuntime` (only because `AIWorkspace`'s interface names it), `AIWorkspace` (declared; nothing in the module needs it since Drive was removed, 2026-11-25), used by the app only; the other two use none. No circles (the script refuses them).
- Every `swiftc` that compiles app files runs it first and adds `-I <out> <out>/lib*.a`:
  `tools/build_app.sh` (compile step), `tools/tests/run_mode2.sh`, the preview scripts.
- Each file that uses a module says `import <Name>`. Not the hidden compiler option (`-Xfrontend -import-module`):
  the import line shows who uses the module (`grep -l "import AIAccounts"` lists its users), and no
  compile command needs one more flag.
- Name: `AI` + the part, never Apple's framework names (`Accounts` is one).
- `run_mode2.sh` stage "Modules on their own": builds the modules alone, runs each module folder's contract test from
  outside (`tools/tests/<part>_contract.swift`, public names only), and its `boundary` file checks that internal names
  (`AccountStore.place`, `SpaceStore.setting`, `SpaceAssets.served`, `Answerer.chatDir`, `Answerer.launchForTests`,
  `NativeSessions.split`, `CloudModels.apply`, `WorkspaceBackup.chats`/`keepPerChat`, the whole `AutoGuard` type,
  `TodoScheduler.retryDelay`, `ProjectWork.leasePrefix`, `TodoStore.encoder`, `ChatTime.calendar`, `CollabLog.maxBytes`/`file`/`Summary` fields, `RoomDocuments.read`, `Discussion.maxRunning`, `Discussion.draft`, the whole `Peer` and `Route` types, `CodexMCP.servers`,
  `OAuthLoopback`, `ExternalMCP.callTimeout`) do not compile outside.
- Tests build the modules with `-enable-testing` only so tests can say `@testable import`: `space_build.swift` for
  `AISpaces` (module insides such as `SpaceCheck`), and for `AIRuntime` the app tests that make their own usage
  readings (`AIUsage`, `UsageWindow` inits) or use its test hooks (`Answerer.launchForTests`/`replyForTests`,
  `StreamParser`): `mode2`, `run_conditions`, `project_work`, `ask_ai`, `collab_log`, `todo_work`, `chat_search`,
  `space_build`, `skill_store`, and the settings preview (`render_settings.sh` builds the modules with `-enable-testing` for it).
  For `AIWorkspace` the app tests that reach its insides (`prepare`, `WorkspaceBackup.run`/`treatAsCloud`/`keepPerChat`,
  `AutoGuard.folder`/`claudeDenied`): `mode2`, `project_work`, `ask_ai`, `chat_search`.
  For `AIProjects`: `project_work`, `todo_work`, `project_info`, `chat_search` (`RunProgress`, `RunTimings`, `TodoData.eligible`,
  `ProjectInfoStore` insides, `ProjectRun.plan`, …). For `AIIntegrations`: `mode2` (`ExternalMCP.refreshAndWait`/`retryAfter`, `MCPPermissions`, `RemoteMCPSession`, `MCPHTTP`,
  `MCPOAuth`, `MCPKeychain`/`MCPFileSecrets`).
  Every app file and every contract test keeps a plain import and sees public names only; the app build
  (`build_app.sh`) has no `-enable-testing`.
- A `public` name in a module gets its reason in this file (the tables below). A new public name is a promise:
  add it to its row, or a row.


### Which tests a change needs
Unchanged `public` names do not mean unchanged behavior: the falsification runs (`docs/modules-history.md`) kept every public
declaration and still broke the app. Use the table: find the promise the change touches, run the module's own
test and the user tests in its row. When the row says "none", or it is unclear which promise a change touches,
run the full test (`zsh tools/tests/run_mode2.sh`). A new promise gets a row, a module check and a user check.

Selective run (T2, 2026-11-13): `zsh tools/tests/run_mode2.sh --affected <paths>` (paths as `git diff --name-only`
prints them). `tools/affected_tests.sh` reads `tools/test_map.txt`: a module's line gives its app tests, and the script
adds that module's contract and those of every module that depends on it; a test file gives its own tests (or ALL when
another test uses what it defines). Paths not in the map, guard devices, `ToolHub.swift`/`Settings.swift`/`main.swift`,
build scripts, resources and Accounts, Localization, Runtime, Workspace and Chat give ALL: the full run, unchanged.
Stages 1, 3-9 and 12, the module build, S1-S3 and mode2's checks outside `runTest` always run (they set up the shared
state and hold the data-folder rules), so only contracts, `runTest` functions, stage 10 and stage 11 (screens) are skipped. Stage 11
runs anyway when a path is under `app/macos/` (it compiles every app file and hosts `TodoCard` from `TodoBoard.swift`),
under `app/modules/AIProjects/` (the card shows its `TodoItem`) or is `tools/tests/screens_idle.swift`; run_mode2 decides
this itself (outside the guarded blocks, so `affected_tests.py` is unchanged). AIChat's view files already give ALL. Without the
option nothing changes. A new row naming a test fails G6 until the map has it.
Test module cache: every compiler in run_mode2 (S1 and S2 included) shares `~/Library/Caches/AI Illuminati/test-cache`,
kept between runs; it holds only SDK clang modules (the app's modules are rebuilt every run). Over 2 GB at the start a run
clears it unless another run holds it; `AI_ILLUMINATI_TEST_CACHE=fresh` uses an empty one. Clearing it by hand (only
while no test runs; the next run rebuilds it and is slower once): `rm -rf ~/Library/Caches/"AI Illuminati"/test-cache`.
The guard changes behind `--affected`, the cache, `-j` and contracts at once (T2, O1, O2, O5-A, O5-B) are in `docs/modules-history.md`.
Guard changes (run_mode2's module block, guard files) are recorded with date and approval in `docs/modules-history.md`, not here.

### AIAccounts (`app/modules/AIAccounts/Accounts.swift`, `ProviderTraits.swift`, `AICapabilities.swift`, `SealedSettings.swift`)
| Promise | Users (files) | Module test | User tests (mode2.swift unless named) |
|---|---|---|---|
| Test home: only `main.swift` picks the real home; others get `AI_ILLUMINATI_TEST_HOME` or a throwaway one; `UserDefaults.app` follows | every file that stores data (`supportDir`, `accountsDir`, `home`, `.app`): Settings, Discussion, ProjectWork, Updater, ExternalMCP, Local, RemoteMCP (Keychain or file), … | contract: test home | run_mode2 stage 1 (rule), stage 3 `real_home.swift`, "test home and settings kept apart", final real `accounts.json` check |
| Save format: `accounts.json` pretty, sorted keys, empty fields left out (older and newer app versions read it) | Settings `AppModel.accounts` didSet | contract: golden file | "the app's account edits keep the shared format" |
| Reading: older lists load; an unknown kind of AI is skipped, not the list | Settings `AppModel.init`, Discussion (chat delete), Local (Ollama `model`) | contract: old lists | "the app's account edits …" (unknown entry), Gemma block |
| An unreadable list is copied aside before anything writes over it | Settings `AppModel.init` | contract: unreadable list | "the app's account edits …" (unreadable list) |
| Backups: a changed list is backed up first, dropped accounts make a `-shrink` copy, limits; no backup → no save, `false` | Settings `AppModel.accounts` didSet | contract: backups | "test home … account backups", "the app's account edits …" (failed backup) |
| Gemini is added once to lists from before it was an entry | Settings `AppModel.init` | contract | none |
| Tool environment: API keys removed, account folder set | Discussion `Answerer` | contract: environment | none (needs a CLI run) |
| Claude Keychain name = Claude Code's rule | Usage (Keychain read) | contract: Keychain name | none (needs the Keychain) |
| `codexHome` | Usage, Pictures, CloudModels | contract | pictures, cloud models |
| `server`, `serverCommand` (2026-11-30): a local model that runs on a local server, not Ollama (address on this Mac and the optional start command); nil = Ollama, left out of `accounts.json` then | LocalServer, Local, Answerer, Settings, LocalModels window | contract: golden file (an entry without them is unchanged) | "local servers …" (editor entries, saved fields) |
| `isSchool`: the setting wins, else the name | Solo, Meeting, Todo, Peer, Enterprise, Settings UI | contract | "school accounts", plain chat (Enterprise), Enterprise lock |
| New account: private (0700) folder, Codex login in a file there, one Gemini entry | Settings `AppModel.add` | contract: new accounts | none |
| `EnterpriseLock` (a stored value only; the rules stay in Enterprise.swift): here so `SpaceManifest` can keep it | Enterprise, Discussion, Solo, Todo, SpaceView, AISpaces | none | "an Enterprise Space is changed only by its organization", Enterprise lock |
| Capability choices are saved in `UserDefaults.app` per account ID and capability. Missing or unknown choices use defaults (terminal, outside-the-sandbox requests and web on, the others off). | Settings by AI | contract: defaults, account and capability isolation, fresh process read | none |
| Sealed permission switches (2026-12-27, `SealedSettings`): `aiCapabilities.*`, `autoApprovalUntil`/`Wait`/`Scope`, `eyeHandsFull` and `modelHubClients` carry an HMAC (a secret in the login Keychain, in memory for tests) in `permissionSeal`, the list sealed too; a value written, deleted or added around the app reads `broken` and its owner takes its narrowest value (a capability off, auto-approval off, safe, 5 minutes, no full access, no external clients) until the app sets it again; a changed list starts again strict (a switch not set since reads broken); no Keychain: every switch reads broken; the first run seals what is there | AICapabilities, AutoApproval, EyeHands, LocalIlluminati, PhonePermissions, ModelHubApp | none (needs the app's Keychain) | `permission_seal.swift` testPermissionSeal, testPhonePermissions, testModelHubAPI |
| `Account.Provider.traits` (2026-12-25, A1): one table of what each provider does (kind, streams, searchOnly, pictures, effort, sessions, ephemeral, userSettings, catalog, maxPromptBytes, paints, youtube); the only `switch` over the provider for these questions; `Account.isCloud`/`isLocal` read its kind | Answerer, EyeCloud, CloudModels, Local, LocalHands, LocalServer, ModelSources, AICapabilities | contract: provider traits | testEye (EyeCloud.allowed: Enterprise, screen off, Gemini, local never), every Answerer path per provider |

`AICapability` and `CapabilityRule` are public so Settings by AI can list the choices and AIRuntime and AIWorkspace
can share the same types. `AICapabilities.rule` is the shared read API and `AICapabilities.set` is the settings
screen's write API. The settings screen decides which choices to offer each provider.
`AICapability.outside` (2026-12-04): Settings by AI's "Outside sandbox" switch, read by AIProjects' `AskLink` before
it offers `run_outside_sandbox` and again before it runs an allowed card.
`SealedSettings` (`read`, `Read`, `set`, `sealed`, `sealKey`, `anyBroken`, `canSeal`, `onBroken`, `onChange`; 2026-12-27): an AI that may run
commands could widen its own switches with `defaults write` or the plist around every card; public because the switches' owners
sit in AIProjects (AutoApproval), AIEye (EyeHands) and AIRuntime (Illuminati's migration), and the App's `PhonePermissions` logs
every change (`onChange`: the iPhone hears of a widening made anywhere) and tells the user of a broken seal (`onBroken`).
`set` runs on the main thread (callers off it wait for it and must hold no lock the main thread takes): a ModelHub
approval writing from a socket thread under the lock hung the app (2026-12-27). `canSeal` (2026-12-27): whether a change
can be sealed now, so ModelHubApp shows a broken client list's re-approval card only when the approval can be kept.
`AICapabilities.key` (2026-12-27): the stored key of one switch, so Illuminati's migration and the tests write it through the seal.
`AICapability.userSettings` (2026-12-04): Settings by AI's Claude-only "My Claude Code settings" switch (off by default;
always `.off` for Enterprise and non-Claude accounts, enforced in both `AICapabilities.rule` and `AICapabilities.set`).
Read by AIWorkspace's `WorkspaceInvocation.arguments` to optionally merge hooks, `permissions.allow`/`deny` and personal
`mcpServers` from `AccountStore.home` (`~/.claude/settings.json` and `~/.claude.json`, isolated to `AI_ILLUMINATI_TEST_HOME`
in tests).
`ProviderTraits` (`Kind`, `Pictures`, `Catalog`, the fields), `Account.Provider.traits`, `Account.isCloud`, `Account.isLocal`
(2026-12-25, A1 of docs/THREE_PART_PLAN.md): "does this provider do X" was asked as `provider == .x` in many modules;
public so AIRuntime, AIChat and App ask the one table instead. Data only: how a CLI does it (arguments, parsing) stays in
AIRuntime. Names follow `ModelAbility` (plan 2.3): `ephemeral` is the plan's no-transcript flag, `sessions` its resumable session.
`ProviderTraits.ToolRules` and `toolRules` (2026-12-25, B8): which form its CLI takes the app's tool bridge and folder rules
in (`flags` Claude, `config` Codex and its managed policy, `plugin` agy, `app` this Mac). AIWorkspace keeps writing those
rules (it owns them and AutoGuard) and switches on this form instead of the company, like `Catalog` for model lists.

### AILocalization (`app/modules/AILocalization/Language.swift`)
Only `L()` and `AppLanguage`: every part uses them, so they depend on nothing (no shared "Core" module).
Chat notices (`localizedNotice`) belong to the chat: `ChatWindow.swift`.
| Promise | Users (files) | Module test | User tests (mode2.swift unless named) |
|---|---|---|---|
| `L(ko, en)` gives Korean only when `AppLanguage.current == .korean` | nearly every app file (`grep -l "import AILocalization"`) | none (one line) | "macOS language, default rule localization …", render_chat (both languages) |
| `resolve`: the first Korean or English entry wins, else English; read once at launch | `AppLanguage.current` | none | "macOS language …" (resolve checks) |
| `current` can be set from outside (tests switch it and put it back) | mode2.swift, render_chat.swift | none | "macOS language …" |
| `locale`: ko_KR / en_US | Usage, ChatWindow, MenuCards, ProjectInfoView (dates) | none | "chat times …" (language given) |

Public: `AppLanguage` (`current`, `resolve`, `locale`, its cases) and `L`. That is the whole file.

### AIModels (`app/modules/AIModels/`: AIModels, ModelHubValues, ModelPicture, ScreenValues, ModelStore), 2026-12-22
The one list of models on this Mac and the user's choices about them: which model each role uses (`eye.pointer`,
`image.draw`, `image.edit`, `music.gen`, plus cloud+local `chat.judge` and `eye.step`), pins, last use, models added by
name, profile changes, checks passed, and the ModelHub value types (A7, 2026-12-25). Data and rules only, under AIRuntime:
the engines register readers of their files (`ModelSources`), so no Runtime internals open up, and a later helper app (Eye)
links only this small module. Installed, size and place are never saved: every scan reads the disk, so models added or
removed outside the app (`ollama rm`, `hf`) keep the list right.
| Promise | Users (files) | Module test | User tests (mode2.swift unless named) |
|---|---|---|---|
| `models.json` in `AccountStore.supportDir` (test home in tests), pretty and sorted; unknown keys ignored, missing ones empty; an unreadable file is set aside | ModelsWindow, EyeEngine, ImageEngine | contract | testModelSources (models_app.swift) |
| Roles: a pick survives; an old setting (`eyeModel`, `pictureModel`) moves in once, never over a pick, and stays for older apps; `roles` string values also store `"auto:<tier>"`, `"cloud:<accountID>|<model>|<effort>"` (and legacy `"cloud:<id>|<model>"`), and `"local"` without new JSON fields, falling back to `role.defaultChoice` on unknown or disallowed values | EyeEngine.model, ImageEngine.preferred/preferredEdit, ModelsWindow | contract | testEye, testImageEngine |
| `scan`: each source's records once, added models not on disk as not installed, saved status/profile/last use joined | ModelsWindow, EyeEngine (choices) | contract | testModelSources |
| `usedBy`/`unused`: roles and local accounts (an Eye repo an MLX account chats with too) are uses; clean-up = installed, deletable, unpinned, not in effect (`keep`: automatic defaults, the running venv), unused 30 days | ModelsWindow (delete check, clean-up list) | contract | testModelSources |

Public: `ModelRecord` (its `Engine`, `Task`, `Status`, fields, init, `id`, `shortTitle`) and `ModelRole` (`id`, `task`,
`engines`, `kinds`, `defaultChoice`, `title`, `fits`, the four local roles, `chatJudge`, `eyeStep`, `all`): what the window
shows, the engines fill, and ModelHub routes by role. `ModelChoices` (its fields, `init`, and `choice(for:)`: the saved file;
the window reads pins and last use). `ModelStore`: `file`, `unusedDays`, `choices`, `change`
(one locked edit and save), `model(for:)`/`set(_:to:)` and `choice(for:)`/`set(_:choice:)` (roles), `migrate`, `touch`, `pin`,
`usedBy`, `accounts(using:in:)` (the entries a delete removes), `unused`, `register`/
`sourceNames`/`scan` (the list), `add`/`forget`/`markVerified`/`setProfile` (added models), `candidates` (a role's menu).
ModelHub values (`ModelHubValues.swift`, 2026-12-25, A7): `ModelKind` (`cloud`/`local`), `ModelTier` (`small`/`medium`/`large`,
`Comparable`), `ModelAbility` (capability flags shared across providers and models), `ModelRef` (`local(recordID:)` /
`cloud(accountID:model:effort:)`), `ModelInfo` (one row of the model list and capability summary), `ModelChoice` (`auto`/`fixed`/
`localOnly` plus `saved`/`init?(saved:)` for `models.json` `roles`), `ModelAsk` (per-call pick criteria), `ModelPick`
(`picked`/`unavailable`/`none`), and `ModelTurn` (role+text turn value for local prompt encoding without AIChat types).
`ModelAsk.answerer` (A8) lets chat identify the resolved local account answering this turn so the judge reuses only that model.
`LocalLoad` (A9, with `Memory`, `Pressure` and an init): the local model in memory and the Mac's memory as plain values, so
the chat's local chip can read ModelHub's summary without AIRuntime's LocalWatch/LocalGauge types in its signatures.
A10 run values (2026-12-25), so ModelHub's run calls name no engine type (ImageEngine, EyeEngine move to AILocal in D2):
`ModelPicture` (`png`, `made`, init; ModelHub.draw's result, and `ImageEngine.Picture` is now its typealias) and
`PictureMade` (moved here unchanged from AIRuntime's LocalPictureSettings.swift, same Codable keys, so AIChatRecords' saved
`ChatImage.made` reads as before; AIRuntime keeps `PictureMade` as a typealias). Its `number`/`percent`/`fromLabel`/
`editLabel` became public because PictureSettings' panel words call them (one wording for the panel and the line under a
picture). `ScreenPriority`, `ScreenFeed`, `ScreenAnswer`, `ScreenProfile`, `ScreenFailure` (with inits): EyeEngine's
`Priority`/`Fed`/`Answer`/`Profile`/`Failure` as plain values for `ScreenModelSession`; Eye maps them to its own in C1.
F6 (2026-12-25, `ScreenScore.swift`): `ScreenScore` (candidate, log-probability, init), `ScreenScores` (the scores in the
order asked, `prefillMS`/`totalMS`, init, `shares`, `best`) and `ScreenYesNo` (`yes` share, times, init, `answer(sure:)`) are
what `ScreenModelSession.score`/`yesNo` give Eye's fast path (F8 local multiple choice, F11 local check) without engine
types; `ScreenFailure.unsupported` (and the init's `unsupported:` argument) tells an engine that cannot score (mlx_eye
before F7) from a failed call, so Eye takes the next lane instead of retrying.
`ModelListState` (A12, 2026-12-26; `ok`/`reading`/`signingIn`/`signedOut`/`restricted`/`stale(checked:)`/`empty`): a cloud
account's model list as a value, so the models window's Cloud tab tells a cleared list (signed out: sign in again;
restricted: signing in does not help) from a previous one kept offline without comparing the status words;
`CloudModelCatalog.Failure` stays internal.
Internal: `touchEvery` (a use is written once a minute), `uses` (which account runs a record), `ModelRole.allows`,
`ModelTier.savedName`, the cache and encoders.

### AISpaces (`app/modules/AISpaces/`: Space, SpaceLibrary, SpaceTemplates, SpaceWeb)
Depends on `AIAccounts` (`AccountStore.supportDir`: where `spaces/` is) and `AILocalization`. UI and chat callers are in AIChat since C1:
`SpaceView.swift` (sidebar, the Space window, `extension Discussion` for Space actions), `Solo.swift` (chat side:
`deliverSpaceBuild`, `drawSpacePictures`, `syncLibrary`, `spaceRule`), `Pictures.swift` (`extension SpacePictures`).
SpaceWeb stays in this module (WebKit is a system framework, linked by its import): the isolation needs the CSP
and page wrapper (`SpaceCheck`), the asset rules (`SpaceAssets.served`/`file`) and the data writes
(`SpaceStore.setState`) together; a module of its own would have to make those public, so any app file could load a
page around them. Here they stay internal and the app gets one way in: `SpaceWebView`.
| Promise | Users (files) | Module test | User tests |
|---|---|---|---|
| Save format: `manifest.json` pretty, sorted keys, absent fields left out; `state.json` one compact object with sorted keys, at most 10 MB; files 0600, folders 0700 | SpaceView (sidebar edits: `update`, `move`), Solo `syncLibrary`, the Spaces folder rule an AI gets (Solo `spaceRule`) | spaces_contract: save format, data limit, 0600 | testSpaceLibrary (`store.syncLibrary`: "… saved in the shared manifest format", "its files are private", "the bridge's own writes are not edits") |
| Reading an existing `spaces/` folder: missing keys keep defaults, odd values fall back, the id comes from the folder, data that is not one object reads `{}`, broken manifests and hidden folders are left out; the first sync of a build accepts all and rewrites nothing | SpaceView sidebar (`SpaceStore.shared.spaces`), Solo (`SpaceLibrary.all`, folder rule), Route (`named`) | spaces_contract: old folder | testSpaceLibrary ("a copied folder is its own Space": `Discussion.spaceRule`; folders added, set aside), space_web ("a Space with odd data …" through `SpaceFolderHost`), testSpace (Route) |
| Versions and Undo: `versions/<n>/` keeps code, data, info, look; Undo brings code and look back, data only after a migrate; newest 30 stay; restore is a new change | SpaceView (`apply`, `undo`, `restore`), Solo `syncLibrary` (direct edits) | spaces_contract: undo of an old version; space_build | testSpaceLibrary ("Undo of a direct edit", "a data edit is a version") |
| Old per-chat `space.json` becomes template Spaces once (`migrateLegacy`), renamed `.migrated`; a failing file stays | main.swift (launch) | space_build (testSpace) | none (main.swift is not in tests) |
| Checks before saving: `<space-build>` split and parse, refused code (`SpaceCheck`), limits (300 KB code, 10 MB data, 1 GB with files, 40-letter name, migrate 20 KB); a refused change writes nothing | Solo `deliverSpaceBuild`, Discussion `extractState`, SpaceView refiner (`apply`) | space_build | space_build (`Discussion.extractState`), testSpaceLibrary (page put back), mode2 "a chat's Space pictures …" |
| Isolation: CSP before the page, content rules block http(s)/ws/file/ftp/blob, nothing kept (`nonPersistent`), no navigation after the first load, no pop-ups or panels, bridge only from the main frame, pictures only `space-asset://local/<name>` of its folder, migrate in a page of its own (5 s, no bridge) | SpaceView through `SpaceWebView` and `SpaceMigrator.run` | — | space_web (through `SpaceWebView`, public names only; also what a page cannot see: the data store is not persistent, the policy text, a navigation the content rules allow, a hidden picture file) |
| Errors: `SpaceBad(reason)` in the user's language; the reason names what was refused | Solo (draft notes), SpaceView (refiner notes) | space_build ("the reason names …"), spaces_contract (refused write) | testSpace (draft notes) |
| Threads: `SpaceStore` list and changes on the main thread (`dispatchPrecondition`), its static file helpers anywhere; `SpaceLibrary` stamps under a lock, `beginAnswer`/`endAnswer` count writers so a sync waits | Solo (answer threads: `beginAnswer`, `named`, `all`), SpaceView (main) | none | none (a wrong thread stops the app at the precondition) |
| What an AI is told (rules, the change prompt, the folder rule, picture rules) | Solo `spaceRule`, SpaceView refiner | space_build (rule contents) | testSpace ("other messages get no Space rule", folder rule) |
| Pictures: hidden as `space-kept:N` for AIs, put back, requests in order, files in `assets/` | Solo `drawSpacePictures`, Pictures.swift | space_build | mode2 "a chat's Space pictures are drawn by ChatGPT …" |
| Export: one HTML file under 50 MB, else a folder | SpaceView export | none | testSpaceLibrary (export) |
| Schedule (days, hours, overnight) and the sidebar's `shown(at:)` | SpaceView sidebar | space_build | none |

Public names and why (everything else stays internal: `SpaceCheck`, `SpaceRules`, `SpaceBridge`, `SpaceAssetServer`,
`SpacePage`, the migrate page, `SpaceStore.write`/`encode`/`setting`/`setState`/`make`/`shape`, `SpaceLibrary.settle`):
- Stored types the app keeps in chats or shows: `SpaceManifest` (its fields except `template`/`updatedAt`; `createdAt`
  for the contract test's old-date check; `colors`; `shown(at:)`; `init(from:)` because Decodable asks for it),
  `SpaceSchedule` (`days`, `from`, `to`, `parse`), `SpaceDraftNote` and `SpaceSyncNote` (fields and init: `ChatTurn`
  saves them), `SpaceVersion` (history menu), `SpaceRefineEntry` (refine log).
- `SpaceManifest.lock` (an `EnterpriseLock` from `AIAccounts`, 2026-11-11): the Enterprise lock of the chat that made
  the Space, kept after that chat is deleted; SpaceView picks only accounts it permits. An edit of the files keeps it.
- Results the chat side handles: `SpaceBuild` (name, icon, color, html, migrate), `SpaceBad` (`reason`, init: Solo
  makes one for a missing picture), `SpaceLimits` (SpaceView cuts names; one declaration, so all its numbers).
- `SpaceStore`: `shared`, `spaces`, `stateVersion` (SwiftUI watches them), `root`/`folder`/`draftFolder`
  (folder rule, Codex write roots, export), `manifest(at:)`, `manifest(_:)`, `html`, `state`, `reload`, the changes
  the UI makes (`adopt`, `makeFromTemplate`, `apply`, `undo`, `restore`, `update`, `move`, `delete`, `dataChanged`),
  drafts (`saveDraft`, `draftBuild`, `discardDraft`, `pruneDrafts`), `versions`, `refineLog`, `addRefine`, `named`,
  `migrateLegacy`.
- Chat side: `SpaceBuilder` (`split`, `parse`, `rule`, `chatRule`, `refinePrompt`, `refine`: the change loop of a Space's
  box, a refused block back once with its reason; C0 moved it down from SpaceView's `extension Discussion`, which now picks
  the account and sends), `SpacePictures` (`perAnswer`,
  `hide`, `embed`, `Request`, `requests`, `referenceFile`, `chatRule`), `SpaceLibrary` (`beginAnswer`, `endAnswer`,
  `busy`, `all`, `sync`, `rule`, `pictureBlockRule`), `SpaceAssets.dataURL` (a redraw's source picture),
  `SpacePatch.meetingState` (a meeting into a decision log), `SpaceExport` (`fitsOneFile`, `folder`, `document`),
  `SpaceTemplate` (its cases and `name`: the "new Space" menu).
- The page: `SpaceStateHost`, `SpaceFolderHost`, `SpaceMemoryHost` (where its data lives), `SpaceActions` (what it may
  ask), `SpaceWebView` (with what `NSViewRepresentable` asks: `makeNSView`, `updateNSView`, `dismantleNSView`,
  `makeCoordinator`, `Coordinator`), `SpaceMigrator.run` (an enum: the page behind it and its WebKit delegate methods
  stay inside).

### AIRuntime (`app/modules/AIRuntime/`: by file name prefix (36/40, docs/three-part-measure.md "D0 재측정"): `CLI*`·`Cloud*` the subscription CLIs and their quota readers, `Local*` this Mac's models, the rest (Answerer, Cancellation, ModelHub*, Usage, TokenUsage, TokenSync, Zstd) the window both use; local files never name cloud ones)
Runs one AI's command line tool for one prompt and hands back its answer; keeps its sessions; runs the local model
(Ollama); reads usage. Depends on `AIAccounts` (accounts, their environment and folders, `AccountStore.home`) and
`AILocalization`; it cannot import Workspace, Projects, Chat, Face or ToolHub (they are app files, not modules), and it
decides no permission: what to start with comes in a `RunConditions` the caller built (`RunConditions.app` in
`RunConditionsApp.swift`, since W0). Chat-side callers are now AIChat's: `extension Discussion` (`requestDebate` …),
`GeminiLinks.workspaceNote` (names `WorkspaceLevel`, an `extension GeminiLinks` in `Workspace.swift`),
`LocalModel.install` (opens Terminal: an `extension LocalModel` in `Login.swift`), `LocalModelStore`/the Ollama window
(`LocalModels.swift`), `Login` (its `home`/`agyInstalled` now read `ToolHome`), `ChatTurn.Entry.reply` (uses
`ReplyHeadline.split`, which a session needs too).

| Promise | Users (files) | Module test (`runtime_contract.swift`) | User tests |
|---|---|---|---|
| Starts exactly what `RunConditions` says (prefix, wrapper first, environment, folders) | every `Answerer.ask` caller through `RunConditions.app` | fake CLI: arguments and folder seen by the tool | `run_conditions.swift` (golden file, each guard alone), `runtime_app.swift` (the same through the app with a fake CLI) |
| Errors: a tool that cannot start → `missingTool`; a failed exit → `failed(<model note> + last 300 letters of stderr)`; no answer in time → `timedOut`; a picked model the account lacks names the model | Solo, Meeting, Debate, Vote, Peer, ProjectChat, Enterprise (`Answerer.Failure`) | "a failed tool's message is passed on", "missingTool", "a slow tool times out" | mode2 error and fallback checks (debate, plain chat limit handoff), `runtime_app.swift` ("a failed tool's message reaches the app", "a slow tool times out", Claude and Codex) |
| Stop: a stopped token starts nothing; Stop while it runs fails the answer at once (`Cancelled`, or the tool's own exit when the tool ends first: callers look at the token) and ends the tool, its group and every descendant found by parent; with `AI_ILLUMINATI_PROJECT_PROCESS=1` the whole group is killed first | Debate, Solo, ProjectChat, Meeting, Todo (tokens); project work (marker) | "a stopped token starts no tool", "Stop ends … at once", "… the programs it started", "… in a group of its own", "Stop ends a marked tool's whole group" | mode2 "actual process cancellation", testProjectWork "Stop kills foreground and background project writers", `runtime_app.swift` ("Stop ends the answer at once", "… what it started", "… in a group of its own", through `requestDebate`) |
| Time limit: at `timeout` the tool and its descendants are ended | same | "a slow tool times out", "a timed-out tool and its children are ended" | `runtime_app.swift` ("the time limit is kept", "a timed-out tool and its programs are ended") |
| Left processes: with `processGroup` the tool's whole group is killed when the call ends, even after a good answer; without it nothing else is stopped | `RunConditions.app` (project work) | "the process group is stopped when the call ends", "without a process group nothing else is stopped" | `run_conditions.swift` (group flag per kind), `runtime_app.swift` (project work: the watchdog is there, and with it gone the group is still stopped) |
| Threads: `ask` blocks its caller (never call it on the main thread from UI); progress comes on a background thread; `DebateCancellation` and `NativeSessions` are locked, any thread | all callers (they hop to the main thread themselves) | "progress comes on a background thread" | none (a main-thread call freezes the app) |
| Stream events in order: Claude text within one message (a new message starts over; at most ~12 a second, the last text of each message always sent), each tool start as `activity`, each TodoWrite list as it came (`todos(Any?)`, not filtered), where it came; Codex: command/tool/search starts, its text as it is written (app-server's deltas), each finished message | Solo (text, activity), ProjectChat (all three) | Claude and Codex orders | mode2 StreamParser block, `testProjectHandoff` |
| Sessions: a new session starts with its own id (`--session-id` / Codex `thread.started`); the next call resumes it (`--resume <id>`, `exec resume <id>`, app-server's `thread/resume`) with only what is new; a stopped or failed answer marks it for a rebuild and is not retried (only "session not found" is, once, with the full context); the CLI's own compaction keeps the session; an instruction's fixed part (before `NativeSessions.turnMarker`) goes on every call as the system prompt (`--append-system-prompt`, Codex `-c developer_instructions=`), never in the text, and a changed fixed part starts a new session | Attachments, Collaboration, ProjectChat (`nativeSessions.ask`) | session block (new, resumed, stopped, Codex resume, "after compaction the same session id is resumed", "changed fixed instructions start a new session") | mode2 "session delta, image reuse, role separation, session kept after compaction …", project_work "fixed rules … come before the turn marker", `runtime_app.swift` ("after a stopped answer the next message starts a new session") |
| Session save format: `rooms/<room>/ownership.json`, 0600, a JSON array of records `id`, `accountID`, `provider`, `role`, `nativeID`, `context`, `ownBlock` (`[<speaker>]\n<reply without its TL;DR line>` for speakers), `images`, `valid`, and `system` (SHA-256 of the fixed instructions, only when there are some); older files are read as they are; archive and purge keep or remove only what a room recorded | Attachments, Collaboration, ProjectChat, Discussion (delete, archive) | "ownership.json keeps its fields", "an older ownership.json is read", "is private" | mode2 "chat delete removes only its sessions …" |
| Local model: no command line tool, one answer at a time (`gate`), keep-alive and unload | Local chat, Route sorter, Settings, LocalModels window, main (menu) | none (needs Ollama: a fake server in mode2) | mode2 "Ollama on this Mac", "Gemma on this Mac", `run_conditions.swift` ("the local model starts no command line tool") |
| Local model storage (`LocalStorage.swift`): app-managed symlinks from `<home>/.ollama/models` and `<home>/.cache/huggingface/hub` to one user-chosen APFS/HFS+ local root (`ollama/`, `huggingface-hub/`); readlink is the source of truth (no UserDefaults path); never auto-creates model folders; blocks moves on exFAT, non-local volumes, <15 GiB margin, active Ollama/MLX pulls or `OLLAMA_MODELS`/custom Ollama folders; copies to `.partial` with `ditto` (preserving relative HF symlinks), verifies counts, unique bytes, Ollama manifest blobs and HF snapshot symlinks, renames originals to `.bak-<yyyyMMdd-HHmm>`, rolls back on swap or post-swap failure; refuses Ollama start/ask/pull on dangling symlinks and checks actual volume space before pull | Local, LocalModels window, main (mount/unmount) | none | mode2 testLocalStorage |
| Local servers (OpenAI format, `LocalServer.swift`): this Mac's addresses only, no key; the entry's start command runs when the model is asked and the app stops it (and what it started) after the keep time, on Unload, before another local model loads and on quit, and it stops itself when the app is gone; a server started by hand is never stopped; the same `gate` as Ollama | Answerer, Local (unload, loaded, usage), Settings, LocalModels window, main (quit) | none (a fake server in mode2) | mode2 "local servers …" |
| MLX (`LocalMLXCluster.swift` + `app/resources/mlx_cluster.py`): an MLX entry is a local server whose command runs the helper's `serve` (official `mlx_lm server`; two Macs: each starts its own rank with the ring file `mlx.launch` would write, or `mlx.launch` over ssh when the advanced settings name the other Mac); pairing: `listen` runs while paired or pairing and ends with the app, hellos and requests only on the Thunderbolt Bridge (IP_BOUND_IF), the key from Diffie-Hellman over the cable with a 4-digit code on both screens (`pair.json` 0600), every request signed (HMAC, time within 60 s, nonce once) and only the ALLOWED commands run, a rank 1 ends itself after 10 s without rank 0's beat; a model folder on a disconnected disk refuses serve, pull and prep; stopping it asks the helper to end its run first (both Macs) before the process tree is ended (quitting waits 3 s and leaves the helper to finish); serve writes its run record before it touches the other Mac and takes stop signals from its first line; a killed app's run is cleaned at the next start, and a record from before a restart kills nothing (boot time, command line); two-Mac models never vote; the helper keeps everything under `<home>/.ai-illuminati/mlx` and `<home>/.cache/huggingface/hub`, so tests stay in the test home; MLX entries ask for the server's token count (`stream_options`) and the last reply's speed is kept (`LocalServer.lastSpeed`); `usage`/`peer-usage` give a Mac's used memory (Activity Monitor's count), the MLX ranks' footprint and memory pressure, the other Mac's over the pair or ssh ; paired and split by layers, a model on one Mac only runs on both: the Mac with it sends the other rank's part over the cable when the run starts (`mlx_stream.py`: a manifest from mlx_lm's own split, chunks of 64 MB on 4 connections with a token from the pairing key, hooks in the receiving rank so nothing of the weights is written to its disk and every weight it keeps must have come, else it stops), the run is loaded when that rank says ready (not when the port answers), the other Mac's critical memory pressure for 30 s ends a run; a two-Mac model stays 30 minutes after its last reply and other local models (Ollama, servers, pictures here, and the lent Mac's own) wait meanwhile ; the models window's search asks Hugging Face's public model API (mlx-community, text and picture-reading models; a typed name only as owner/name) | LocalServer, main (start), MLXModels window, LocalWatch | none (Python and pretend venvs) | mode2 testMLXCluster, testLocalModelLists, `tools/tests/test_mlx_cluster.py` (two pretend Macs: pairing, refused requests, beats, ssh; weights over the cable both ways with a pretend mlx_lm) |
| Pictures on this Mac (`LocalImageEngine.swift` + `app/resources/mlx_image`, the app's own MLX engine run by the helper's `serve --engine image` on 127.0.0.1:8090): a picture model is pulled as one job (only the files conversion reads, converted to 4-bit one part at a time, `manifest.json` written last, the original removed) into `<hub>/mlx-images`, so a cut conversion is never loaded and moving the model folder takes it along; an unsupported architecture is refused before the download (`model_index.json`), a model a newer app converted is listed but not run; drawing takes the local model's turn, every other local model leaves memory first and the server stops after the keep time like any local server; a request's `ratio:` line goes apart from its English prompt; steps stream back and a cancel or a closed connection stops the picture between steps; img2img (an attached photo, `--from`, an AI's `from:`) sends the picture cropped to its shape as RGB with a strength counted as diffusers does, and needs the VAE encoder, which conversion keeps and pulling a model converted before it again adds alone (its `vae/` only); several models: the [Default] one draws unless a picture names another (`--model`, "model:"), an edit by words (`--edit N`, "edit: image N") goes to a model whose manifest `can` has "edit" (Qwen-Image 2.1, `mlx_image/qwen21.py`), one model in memory at a time (another one's server is stopped first); a model too large to download whole beside its conversion comes in groups (download, convert, remove, then the next; `.parts.json` keeps finished groups); where it stands among the cloud picture makers is `order` (off, last = after the makers with enough usage, first), and a failure hands the request to the next drawer | AIChat (Discussion.pictureDrawers/collectPictures, Illuminati's model menu and its picture models), MLXModels window, Settings by AI | none (Python, a pretend picture server) | mode2 testImageEngine, `tools/tests/test_mlx_image.py` (schedule, PNG, manifest rules, the server with a fake engine), `tools/tests/test_mlx_cluster.py` (pull, convert, list, serve, rm with pretend Macs), `tools/mlx_image_check.sh` (the engine with a tiny random model; needs MLX, project command `test-mlx-image`) |
| Local tool loop (`LocalAgent.swift`): the caller's tools go to a model on this Mac in the OpenAI format; each tool call is run once with its arguments and goes back as a `tool` message under its id; an unknown tool or arguments that are not a JSON object go back as an error naming the fix; at the call limit (`Limits.calls`, 40) it is asked once without tools for a summary; a stopped token sends nothing; an empty reply is asked about once; a `<think>` block is not in the answer. The Hermes tools (`LocalAgentTools.swift`): `read_file`/`search_files`/`patch`/`write_file` with Hermes's arguments run as the bridge's `read_document`/`search_files`·`list_files`/`edit_file`/`write_file`; results with paths relative to the folder, code as plain text (`LINE|text`, `path:line:text`, a diff) and errors as Hermes's `{"error": …}`; the brief always has the tool-use enforcement block. Mistakes (stage 3): broken arguments are asked again once without a word, then repaired where they can be (a code fence, a trailing comma, a missing brace, doubly encoded or wrapped); a tool name in another case, with a prefix, `_tool` or an alias finds its tool; the same call with the same result warns on the third time and is not run from the fifth; one tool failing on one file five times in a row ends the run with an answer without tools; patch finds an old_string off by indentation, line numbers, quotes or trailing spaces (sent as the file's real text), says "already applied", shows the closest lines, and from the third miss on a file says to re-read or rewrite; paths that lost or gained a leading "/" and other tools' argument names work. Long runs (stage 4): past 3/4 of `Limits.contextTokens` older results shrink, then the middle is folded into a summary; the brief and the task stay. Hands (stage 5, `LocalHands.swift`): off by default and per local account; on, an answer whose run has hands is the loop's, with no patch or write_file when it may only read, run_check when the bridge offers project_run, its steps shown and the bridge closed at the end | `tools/illuminati_agent` (the benchmark), Answerer (hands) | "the loop ends with the answer …", "each tool call is run once …", "at the call limit …", "a stopped token sends nothing", "an empty reply …", "the Hermes tool names", "read_file numbers the lines …", "search results are path:line:text …", "patch returns a diff", "a bridge error comes back in Hermes's wording", "an old_string with the wrong indentation …", "a patch sent twice …", "the same call with the same result …", "a long run shrinks older results …", "with hands on the answer is the loop's …" | `tools/tests/test_illuminati_agent.py` (the command with the file bridge and a fake model), `testLocalHandsThroughApp` (the app's bridge) |
| Local model gauge (`LocalGauge.swift`): nothing is read while no local entry is set up and on; which model is in memory every 15 s (5 s while one is, and at once when a local answer starts or ends); memory used counts app memory + wired + compressed (no file cache) and the model's part never exceeds it; the GPU (whole Mac, IOAccelerator) only while a chat window's chip asks, once a second, 60 s kept; the other Mac's memory only when the usage panel opens during a two-Mac run, at most every 10 s | main (panel), ChatWindow (title bar chip) | none | mode2 testMLXCluster (loaded entry, engine, memory parts, minutes), `tools/tests/test_mlx_cluster.py` (`peer-usage`) |
| Codex with progress runs on `codex app-server` (`CLICodexAppServer.swift`, docs/CODEX_APP_SERVER.md), exec's other calls stay: exec's arguments become `-c` settings + `app-server` (one it cannot read stays on exec); initialize → thread/start (or thread/resume with the session id; `ephemeral` for `--ephemeral`) → turn/start; its notifications are written as exec's events (thread.started, item.*, turn.completed with the new thread's tokens), so sessions, the model log and the app's token ledger read them as before; the answer is the turn's final answer; a failed turn is a failure with its error; with `RunConditions.permission` a sandboxed run asks (the caller's allowed asking policy replaces `never`; danger-full-access and existing asking policies keep their policy) and each approval request becomes a `NativePermission` (command: Bash with the whole command out of its shell wrapper, else "Codex command"; host: SandboxNetworkAccess, accepted for the answer; file change: Write/Edit with its paths), answered accept/acceptForSession/decline; without one, or once the answer ended, declined; other server requests refused (elicitation declined); Stop and the time limit send turn/interrupt, then end the server | Solo, ProjectChat (every Codex answer the user watches) | "a streamed Codex call starts app-server …", "each request gets its answer", "the questions, in order", "a command is asked whole …", "without a question to ask, every approval is declined …", "Stop interrupts the turn, then ends app-server", "a failed turn's error is passed on", "an ephemeral Codex answer records its turn's tokens", "app-server resumes the saved thread …" | `run_conditions.swift` (project chat on app-server, including managed full auto with the approval timer), `chat_cli.swift` (the fake CLI speaks app-server) |
| Steering (Claude with progress and `RunConditions.steering`): the input stays open (`--input-format stream-json --replay-user-messages`); a message is written only while a tool of the main conversation runs; one replayed before the first result is told once (`onRead`) and belongs to that answer; one never written, or written and not read by the result (the call is then ended, so it never becomes a second answer), comes back from `close()`; the first result is the answer. Claude Code's reading between tool calls is measured (2.1.300), not documented | Attachments (`requestDebate`), ProjectChat (project work), Discussion (`enqueue`, `afterRun`) | "a message written while a tool runs is read into the answer, once", "… offered while the AI writes is not written; it comes back", "… written but not read before the result ends the call" | testQueuedMessages (the chat's side of the channel) |
| Usage readings and cloud model and thinking picks (stored per account in `UserDefaults.app`) | main, MenuCards, Settings, Solo, Meeting, Peer (auto pick by usage) | none | mode2 "menu bar …", "plain chat (auto pick 10% …)", testCloudModels |
| Token counts from the CLI logs (read only), by UTC hour, model, session and working folder (kept in `token-usage.json`, version 3): a Claude message once with each field at its highest (a grown later line adds only the rise, in its first line's hour; one counted in another file is not counted again); a Codex session (the UUID in its file name) up to its highest running total once wherever it is (sessions, archived_sessions, `.jsonl.zst` read by the module's own zstd decoder, copies), reasoning a part of output; Gemini (agy) model steps with no account; only new lines read later; a rewritten log counted from what it has now; a deleted log keeps its sums; the older format's deleted logs stay as day sums (`legacy`) and their archived copy adds only what came after; unused tool folders = outside the app split by the program that wrote them; app calls without a log (Claude `--no-session-persistence` asks `--output-format json`, Codex `--ephemeral` asks `--json`; plain text still answers) recorded once from the CLI's usage with `RunConditions.usageKind` (`token-usage-app.jsonl`) | TokenStats window, Answerer | "a Claude message split over lines counts once …", "a grown message adds only the rise …", "a message already counted in another file …", "a Codex running total …", "the archived .zst copy of a session adds only what came after", "a copy of a session adds nothing", "a broken .zst …", "a deleted log keeps its sums", "a rewritten log …", "Gemini's model steps are counted with no account …", "outside the app …", "app calls without a log are counted once …", "the older format's deleted logs stay as day sums", "an archived copy of an old-format session …", "a worktree's project is its repository" | testTokenStats, testRunConditions (the added output flags) |
| Every Mac's ledgers (TokenSync, version 2): each Mac writes only its own whole file with a revision; syncing again changes nothing; a correction replaces the old copy; a half-synced file keeps the last whole copy; version 1 files read as day sums; a session on two Macs counts once (`TokenLedger.together`) | TokenStats window | "another Mac's ledger comes back whole …", "syncing again changes nothing", "a correction (fewer tokens) replaces the old copy", "a half-synced file …", "an older app's daily sums …", "a session on two Macs counts once …" | testTokenStats |

Public names and why (everything else stays internal: `Answerer` itself since B9 (below),
`StreamParser`, `NativeSessions.split`/`load`/`save`, `CloudModels.apply`/`noteSeen`, `ClaudeUsage.binary`, the HTTP
streams `LocalStream`/`PullStream`, `LocalModel.ask` and the Ollama requests):
- `Answerer` is internal (B9, 2026-12-25): no file outside AIRuntime names it (App's web search fallback in
  RunConditionsApp asks `ModelHub.ask`; no model window uses it), so features run models only through ModelHub
  (`ask`, `stream`, `chromeTools`, `toolForTests` wrap it). S2 checks `Answerer` as a hidden type.
- `ModelFailure` (`missingTool`, `failed`, `timedOut`; was `Answerer.Failure`), `AnswerProgress`: every call's result and
  its progress (every caller).
  `AnswerProgress.model`: actual ID from the answering call (Claude stream, Codex thread log/current turn_context,
  Gemini conversation log/final PLANNER_RESPONSE; Codex assistant event as fallback). Sent once before success;
  empty means checked but unavailable, nil on older stored replies remains absent. The chat saves it beside the name.
  Visible stateless Codex answers omit --ephemeral so the CLI retains its model log; auxiliary calls keep it.
  Log attribution is read only, ID-bound and bounded to 4 MiB plus the first metadata line; ambiguous or missing logs
  never reuse another call. Checked by testCloudModels fixtures and runtime_contract fake subprocesses (including Gemini).
- `AnswerProgress.session` (2026-12-01): the Codex thread / agy conversation id this call printed (one UUID, else
  none). The chat looks for the image tool's pictures only in that thread's / conversation's folder, so two answers of one
  account at the same time do not take each other's pictures (Pictures.newImages; testChatMarkdown).
- `CLIPictures.new` (2026-12-25, A4; Gemini A5): the pictures an AI's own image tool saved during an answer, found by its CLI
  adapter (`CodexCLI.newPictures`: generated_images/<thread>/…; `GeminiCLI.newPictures`: agy's brain/<conversation>/…). The
  chat's `Pictures.newImages` calls it for every account, so the CLI's folder layout stays in the runtime; ModelHub's
  `newPictures` replaces it (A10). Checked by testCodexCLI, testGeminiCLI and testChatMarkdown.
- `CLIPrompt.notes` (2026-12-25, A6): what the chat's prompt tells a provider's AI about commands in a turn that may only
  look (`CLIAdapter.promptNotes`; Claude: look with ls/grep/rg, its sandbox writes only its own folder; "" for the others:
  the chat's own "Do not run commands."). Solo.composeInstruction used to choose this line by `provider == .claude`; the
  CLI's sandbox is runtime knowledge. ModelHub takes it with the call (A10). Checked by testClaudeCLI and testProjectWork.
- `AnswerProgress.agent(AgentProgress)`: Claude subagent activity grouped by each Agent (or Task) call's
  `toolUseID`, including nested calls. Chat consumers can read the `kind` (started, text, tool, finished), launch
  metadata (`description`, `subagentType`, `prompt`), `text` (assistant text, tool input summary, or result preview),
  `toolName`, and `failed`. Foreground results and background launch errors finish from the matching caller's
  tool result. Background runs finish from a correlated `task_notification` on the same stream, with its summary
  as the preview and stopped runs marked unsuccessful. If the CLI closes the stream or omits that notification
  or its correlation IDs, no finished event is emitted for the running background agent.
  Streamed Claude calls request complete subagent text via `CLAUDE_CODE_FORWARD_SUBAGENT_TEXT`. Forwarded
  messages increase the raw stdout buffered per call, the amount scanned by downstream parsers, and the size of
  `last-call.jsonl` when runtime call logs are enabled. `testClaudeAgentStream` checks lifecycle routing and
  isolation from main text, activity, and TodoWrite.
- `RunConditions` (all seven fields, `init()`) and `RunConditions.Folders` (an explicit `init`): the app builds them
  (`RunConditionsApp.swift`); the fields are what the caller decides. `steering` is set by the chat (`Discussion.steered`)
  for the one AI answering alone. `permission` (2026-12-04) is set by the app for a member Claude without full access: a
  call with progress then runs in `manual` with `--permission-prompt-tool stdio` instead of `dontAsk` and its input open
  (handshake first), and each `can_use_tool` request is answered by it (AIProjects' `AskLink.native`, the approval card).
  A member Codex without full access also sends approval requests to this callback through app-server.
  `RunConditions.codexApprovalPolicyForRequests` lets the app supply the policy chosen by AIWorkspace so
  CodexAppServer can replace `never` when a handler is available. A nil policy disables the handler and keeps
  the managed proxy's allow list inactive. A run that already uses an asking policy keeps that policy.
- `NativePermission` (`tool`, `input`, `summary`, `blockedPath`, `call`, `over`, `init`) and `NativeVerdict` (`allow`, `deny`): what
  the permission question carries to the caller and back, so the runtime decides nothing and knows no card. `over` is true
  once the call's input closed (the answer ended): a card still open then closes. `call` is one id per Claude or Codex call, so
  the caller's card limit is per call, not per turn. `suggestions` (2026-12-04): Claude's `permission_suggestions` as
  rule strings ("Bash(make test)", "WebFetch(domain:pypi.org)"; only addRules with a tool and its content), so the card
  can remember exactly what Claude would. Checked in runtime_contract (fake CLI).
- `SteerChannel` (`init`, `live`, `offer`, `close`, `onRead`): the chat hands messages sent while it answers to the running
  answer and gets back what was read and what was not; strings only, so the runtime knows no chat type. Its call side
  (`attach`, `detach`, `tools`, `read`) and `SteerLink` stay internal.
- `ModelHub.chromeTools` (`Answerer.chromeTools`): Claude in Chrome's allow rule. Answerer adds `--chrome` and this rule only for a Claude
  account whose Chrome setting is "on" and only in answers with progress; Workspace's folder rules keep it when they
  replace `--allowedTools` (they see `--chrome` in the original arguments). Checked in run_conditions (testCapabilityLaunches).
- `Answerer.stream` (2026-12-23, Eye 7/9; internal since B9, outside callers use `ModelHub.stream`): `ask` for a caller that acts on the reply while it is written. Claude gets
  stream-json with partial messages and `onText` the whole text after every piece (no 80 ms throttle, a finished line
  must not wait for the next piece); the same timeout, cancellation and result, no Chrome (internal
  `RunConditions.textOnly`) and no other progress. Other providers answer whole through `ask`. Public because
  AIRuntime's EyeCloud is its first caller but the App may stream another one-shot call later; checked in testEyeCloudCLI.
- `ModelHub.toolForTests` (B9; `Answerer.toolForTests` before): the only public test hook, so `runtime_contract.swift` can run a
  fake CLI from outside; the app never sets it (run_mode2 stage 1 checks that no app file names it).
- `DebateCancellation` (`init`, `isCancelled`, `child`, `attach`, `detach`, `cancel`, `end`): the app makes the tokens
  and stops its own processes the same way (project commands in ProjectWork, document reading in MaterialReader and
  Workspace, the updater).
- `RunCancellation` (`= DebateCancellation`), `RunProgress` (`= AnswerProgress`), `ModelFailure` (its own enum since B9)
  (2026-12-25, A7): execution-contract aliases so ModelHub (A8–A10) and feature migrations (B/C) use the target names now
  while the underlying types move to `AIModels` in D1.
- `NativeSessionCall` (the type only: `ask` hands one to the caller's closure, which passes it back), `NativeSessions`
  (`init`, `ask`, `directory`, `eligible`, `pinnedAccount`, `reset`, `purgeRoom`, `turnMarker`: AIChat's instruction puts
  it between the chat's fixed rules, which a session takes as its system prompt, and the turn's own part).
- `ReplyHeadline.split`: the chat's headline and the session's own block must cut a reply the same way.
- `ToolHome` (`path`, `agyInstalled`): where the tools live (the user's home, not the test home); `Login` and Settings.
- `GeminiLinks` and `toolNote` (what agy is told in plain chat): `Workspace.swift` adds the workspace note and
  `RunConditionsApp.swift` agy's web rule (`allowWeb`, it writes agy's settings) to the same type; `RunConditions.beforeStart` is how the app runs that
  rule just before the tool starts, so the runtime changes no permission itself (review, 2026-11-11).
- `CloudModels.model`, `set`, `valid` and `Choice` read, store and validate the picks shared by chat and Settings.
  `choices`, `choiceTitle` and `catalogStatus` supply the account-specific menu rows, observed Claude version titles
  and status to the Mac and phone. `refreshCatalog` starts an account lookup from a picker, `catalogChanged` redraws
  the Mac pickers, and `loginChanged` lets the app invalidate a replaced login and refresh its catalog.
  `CloudModelPicker` and its initializer share the Mac picker between AIChat and the app’s AI settings.
  `RemoteChats.composer` accepts a refresh request from the phone’s new-chat picker.
  2026-12-15: `RemoteChats.drawCheck` takes `attached` (photos in the phone's box), so its /draw reading checks the starting
  picture the same way the Mac's panel does.
- `CloudEffort` (`all`, `levels(for:)`, `picked`, `set`, `level`): the Settings by AI Thinking column (the levels each
  account's model takes) and the chat's label beside the model (Auto = medium, high for important work, xhigh for big work).
  `RunConditions.thinkHard`/`thinkingHard(_:)`, `thinkHarder`/`thinkingHarder(_:)`: the chat side marks important work
  (project work, review, meetings, several views, votes, ask_ai) and big work without the runtime knowing those features.
- A chat's own model and thinking (2026-11-26, the message box's pickers): `RunConditions.model`/`effort` and
  `picking(model:effort:)` carry the chat's picks into one call (the chat decides which calls and accounts get them;
  the runtime only puts them before the account's Settings value), `CloudModels.model(_:picked:)` and the `picked:`/`model:`
  parameters of `CloudEffort.level` and `levels(for:model:)` resolve them, and `CloudEffort.title` names a level for both
  the Settings column and the chat's picker. AIChat keeps the picks in `ChatConfiguration.model`/`effort`.
- `LocalModel` (65 names: variants, the catalog and its entries, fit by memory, Ollama's library, installed/loaded
  models, pull, delete, keep-alive, the gate, `server` for mode2's fake server, `Prompt`/`prompt(_:)`: what Settings
  by AI → Instructions gives a model on this Mac, full, short + facts or short, read by the chat side and Answerer) and `LocalUsage.read`: the Settings
  Ollama section, the Ollama window, the menu and the Route sorter use all of them. It is the largest public part:
  model management came with the file (`Local.swift`); splitting it from running is a later step.
- Local model sizes (2026-12-02, `LocalTuning.swift`): `LocalModel.Tier` (`small`/`medium`/`large`, `letter`),
  `tier(_:probe:unknown:)` (`unknown`, 2026-12-06: what a size nothing tells counts as; the [Skills] list takes medium), `Budget`/`budget(_:)`, `fullPrompt(_:)` and `Prompt.auto`: AIChat builds the short prompt for a small
  or medium model (how many turns and facts) and the meeting speech, Answerer skips the file protocol, and Settings by
  AI shows Auto's size. Sampling, num_ctx and the answer limit stay internal. `LocalChat` (`encode`, `isEncoded`): the
  short prompt as system/user/assistant messages, encoded in the one prompt string every chat path hands on (sessions,
  pictures, folders, meetings) so no path changes its signature; Local and LocalServer decode it into the request.
  `LocalChat.encode(_:small:)` (2026-12-03): a medium model's prompt also carries a small model's, because Answerer may
  hand the answer to a smaller model when the first cannot start; Answerer keeps the one for the model that answers.
  `RunConditions.hands` gets the answering model's `Tier` (2026-12-03): the App gives a small model only looking tools.
- `LocalThinking` (2026-12-01: `levels(for:)`, `switches`, `steps`, `picked`, `set`, `level`, `title`, `choice`): a local
  model's thinking, picked on its Settings → Accounts row and in Settings by AI's Thinking column (one value for both).
  Auto is off in chats and on for `RunConditions.thinkHard` work; Answerer resolves it and the requests carry it
  (Ollama `think`, MLX `chat_template_kwargs`). Kept apart from `CloudEffort`, whose levels local models do not take.
- `LocalServer` (`address`, `isServer`, `account`, `title`, `models`, `presets`/`Preset`, `defaultAddress`, `stopAll`):
  the models window's local server section and editor (checking an address, the example list from `local_models.json`),
  Settings (saving an entry, the row's label and menu) and main (stopping a started server on quit; `quitting:`
  (2026-12-01) waits only a few seconds for an MLX run, so Quit does not hang on a far-away Mac). Starting,
  stopping, asking and the stream stay internal.
  `LocalServer.Speed`/`lastSpeed` (2026-12-01): the models window shows the last reply's tokens per second and wait for
  the first token.
  `LocalStats` and `AnswerProgress.stats` (2026-12-02): each reply of a model on this Mac reports its speed (Ollama's own
  counts and times, a server's token count over its pieces' time; the wait for the first word, the whole time) once it
  succeeded; AIChat keeps it with the reply (`ChatTurn.finalStats`, `Entry.stats`) and shows `line` under it, `details`
  on hover, and the iPhone row beside the model.
- `MLXCluster` (2026-12-01: `port`, `address`, `Entry`/`catalog`, `isMLX`, `isPair`, `command`, `account`, the helper's
  state as values `Status`/`Facts`/`Link`/`Venv`/`Memory`/`Model`/`Running`/`Busy`, `status`, `configure`, `settings`,
  `update`, `versionName`, `pull`, `remove`, `stop` (`wait:` for quitting), `cleanup`): the models window's MLX section (install and update MLX,
  the two-Mac link card, MLX models with install and delete) and main (cleanup at start). Running the helper stays internal.
  2026-12-05, pairing over the cable: `pair`, `cancelPair`, `unpair` ([Connect], [Cancel] and the ⋯ menu of the link
  card), `releaseHere` (the lent Mac's [Clean Up Now]), `peerName` (the menu's other-Mac line: the pair's name or the
  ssh name), the pair's state in `Link` (`mode`, `paired`, `pairing`, `code`, `pairedSince`, `listening`, `seenS`,
  `found`, `log`, `badSig`), `Busy.beatS` (the lending Mac's last beat) and `Facts.hubOk` (the other Mac's model disk). Keeping
  `listen` running stays internal (cleanup at start and `pair` start it).
  2026-12-07, the models window's MLX search: `Found` (an mlx-community model that writes text: repo, guessed size,
  downloads, reads pictures), `search` (Hugging Face, text and picture-reading models only), `downloadGB` (the files'
  own size, which also says a typed name exists) and `validRepo` (the search field: is the text a full owner/name).
  2026-12-15, a two-Mac model on one Mac only: `Facts.stream` (the other Mac's app takes and sends a part over the cable,
  `mlx_stream.py`): the models window lists such a model as ready ("goes over the cable as it starts") instead of asking
  to download it there. `LocalModel.pairKeepAlive`/`pairKeepAliveChoices` (10/30/60 min, 30 unless chosen): the account
  row's keep menu for two-Mac models (Settings). `LocalModel.unload(keepPair:)` and `LocalServer.stopAll(keepPair:)`:
  closing the chat window leaves a two-Mac model to its own keep time. Blocking other local models meanwhile
  (`LocalServer.pairBlock`) stays internal; `LocalServer.isPairBlock(_:)`: AIProjects' `ProjectWork.isBusy` lets a TODO
  whose local model waited try again later without counting an attempt.
- `ImageEngine` (2026-12-14, pictures drawn on this Mac): `Entry`/`catalog` (local_models.json's "images" list: title,
  repo, converted and download size, note), `Model`/`installed`/`chosen` (converted models read from their manifests; the
  first runnable one draws), `draw` (AIChat's collectPictures: one request to PNG data or why not, with its steps),
  `pull`/`remove` (the models window's picture section). Ports, the start command and the stream stay internal.
  Parsing and the size guess stay internal.
  2026-12-15, settings per picture (`LocalPictureSettings.swift`): `draw` returns `Picture` (the PNG and its `PictureMade`, what the
  server really used, so the chat keeps the seed with the picture); `Model.shift`/`Model.defaults` (the model's own size, steps
  and shift for the panel's preview and `/draw help`). `PictureSettings` (its fields and init, `ratios`, `Option`/`options`,
  `Defaults`, `typed`/`Typed`, `optionName`, `option(named:)` (aliases such as --step), `completions`, `pixels`, `preview`, `request`, `help`): one option table and one
  parser for AIChat's `/draw`, its option panel and the phone page (through RemoteChats), so the three never read a line
  differently. `PictureMade` (fields, init, `line`, `command`, `again`, `note`) is Codable because AIChatRecords' `ChatImage`
  saves it (since A10 it lives in AIModels; the name here is a typealias). Checking one value (`set`), conflicts, the server body and the AI block's lenient parse stay internal.
  2026-12-15, img2img: `draw(source:)` (the starting picture: an attached photo or one of the chat, cropped and sent as RGB),
  `startingPicture` (the "from:" of an AI's block, so AIChat finds that picture in the chat before drawing), `Model.img2img`
  (the model has the VAE encoder: the models window's "Get Photo Part", /draw's check), `Picture.made` became `var` (AIChat adds
  the chat's picture number). `PictureSettings.strength`/`from`, `defaultStrength`, `img2img` (steps that run and the photo
  share, the same numbers as mlx_image/schedule.py), `pixels(source:)`, `preview(attached:)`;
  `PictureMade.strength`/`ran`/`keep`/`from`.
  2026-12-15, several picture models (Qwen-Image 2.1 Turbo beside Z-Image): `preferred` (the models window's [Default]),
  `chosen` (now the picked one, else the catalog's first), `model(named:)` and `model(for:)` (which model draws a picture:
  `--model`/"model:" or an edit's model; AIChat's /draw checks and speaker line use the same choice), `Model.alias`
  (the short name a copied command writes), `Model.can`/`edits` (the manifest's draw, img2img, edit, alpha: the models
  window, the AIs' rule and the edit check), `Model.multiple`/`strength` and `Defaults.multiple`/`strength` (sizes in
  multiples of 32 and a gentler img2img default for Qwen, so the panel's preview and the crop match the server).
  `PictureSettings.model`/`edit` (`--model`, `--edit N`, the AIs' "model:" and "edit: image N" lines) and their init;
  `PictureMade.repo`/`edit` (kept with the picture: its Copy names the model and the edit).
  2026-12-22, roles (AIModels): `preferred` reads and writes the `image.draw` role (the old `pictureModel` setting moved in
  once), `preferredEdit` the `image.edit` role (the edit's model when it edits; the models window's roles tab).
  2026-12-15, one way to the picture models: `Order`/`order` (Settings by AI → Illuminati's picture maker, off/last/first:
  where this Mac's picture model stands among the cloud picture makers; read by AIChat's pictureDrawers, set by the App's grid).
- `EyeEngine` (2026-12-21, Eye of Providence's model, `app/resources/mlx_eye`, run by the helper's `serve --engine eye`
  in its own eye venv): `choices`/`model` (the panel's model menu; 2026-12-22 `models` became `choices`: the "eye" list of
  local_models.json, `Entry`/`catalog`, then Eye models the user added in the models window; `model` is the AIModels
  `eye.pointer` role, the old `eyeModel` setting moved in once), `Profile`/`profile` (2026-12-22: the keyframe budget,
  context or exact crops and re-key share per model, from the list's measured values with the user's changes on top;
  the App loop reads them instead of "is it the first model"), `rekeyShare` (how much of the screen may change before
  the app sends a keyframe instead of parts: the 2B model cannot point inside parts), `isOn` (the panel's state; while on,
  `LocalServer.pairBlock` refuses other local models with its words, so a TODO waits, and `stopAll` keeps it unless
  quitting or `eye: true`, the model folder moving), `engineReady`/`modelReady`/`install`/`pull` (the panel's setup
  buttons), `start`/`stop`, and the steps `keyframe`/`delta`/`decide`/`reset` with `Fed`, `Answer` and `Failure` (the App
  loop sends pictures and turns an answer into an action for AIIntegrations' `EyeHands`). Its port, start command, account
  and HTTP stay internal. `LocalServer.stopAll(eye:)`: LocalStorage stops it before moving the model folder.
- `ModelSources` (2026-12-22, `LocalModelSources.swift`: `registerAll`): the App registers AIRuntime's readers of the disk with
  AIModels' list at start (Ollama manifests, the Hugging Face cache as Eye and MLX records, picture manifests, the
  user's local servers (listed, never deleted), the engines' venvs, Apple's speech recognition). Each reads files only (no helper run, nothing started); the readers and
  the use notes (`touch` from `LocalServer.ask`, Ollama's `ask`, `ImageEngine.draw`, `EyeEngine.start`) stay internal.
  Tested in testModelSources (models_app.swift).
  2026-12-22 (models window): `ModelSources.remove` (deletes a record's files the engine's own way: Ollama, `hf cache rm`,
  the picture folder, `MLXCluster.removeVenv` for an engine folder; refuses Eye's model while Eye runs on it),
  `MLXCluster.removeVenv` (mlx_cluster.py `venv-remove`: keeps the newest venv of each kind and one a server runs from),
  `EyeEngine.start(repo:)` (another model than the role's, for the check). `EyeCheck` (`Box`, `Goal`, `Fixture`, `Result`,
  `fixture`, `run`): the Eye tab's Check of an added model on the drawn screen of `mlx_eye/check.json` (the App draws it at
  points); 4 of 5 clicks in their boxes (12 pt margin) mark it verified in AIModels. Scoring is internal (`point`, `hit`).
  Tested in testModelSources. Moved to AIEye in C4 (2026-12-26).
- `ModelHub` (A8, 2026-12-25) exposes `pick` for features to request a role (B2 adds `pick(_:_:accounts:usage:probe:)`
  so chat routing and Settings status pass their own accounts/usage and skip Google's network probe on the main thread),
  and `choice` and `set` for settings and menus to share its saved selection. `update(accounts:usage:)` lets App startup feed the same account and usage
  snapshots as the menu, including sign-outs, without polling credentials on a pick. CloudResolver and LocalResolver
  stay internal. A fixed selection fails closed. Tested in testModelHub (models_app.swift).
  A9 (2026-12-25) adds the list and capability calls features read instead of the catalogs: `models(for:)` (a cloud
  account's CloudModels.choices or the local AI's Illuminati.models as `ModelInfo`, tiers by the small/mid name words and
  LocalModel.tier, abilities by provider traits and the model's values), `info(_:)` for an account (the model it answers
  with) and for a `ModelRef`, `candidates(_:_:)` (a role's menu rows, grey ones with `unusable`; the general form of
  EyeCloud.entries/excluded), `usage(_:)` (the menu's last reading), `online` and `localLoad`. `unusable` holds only
  every model's reasons (sign-in, no usage, a failed model, not listed, offline; CloudResolver.unusable, which
  EyeCloud.unusable now calls after its own); consent and screen permission stay with the feature (`ModelAsk.allowed`).
  Tested in testModelHubList (Eye's menu rows = `candidates(.eyeStep)`; `models(for:)` = the catalogs).
  C2a (2026-12-25, 26/40): `pick(_:_:accounts:usage:probe:choice:)` takes a choice not saved yet (Eye's menu tries a new
  one while Eye is on and saves it only once the switch worked; nil: the role's), and `candidates(_:_:accounts:usage:)`
  reads the same explicit accounts and usage as that `pick`, so Eye's menu and its steps read one source. Tested in
  testEye (testEyeBrainMove: the old `eyeBrain` values pick as before, a picked model with no usage or an Enterprise one
  is unavailable, the menu = EyeCloud.entries/excluded).
  C2b (2026-12-25, 27/40, `LocalScreenSession.swift`, `ModelHub.swift`, `ModelHubRun.swift`): Eye runs local and cloud
  steps through ModelHub alone (`LocalEyeBrain` caches the active `screenSession(screenModel)` across a run, and
  `decideCloud`/`verifyCloud` call `stream`/`ask` with `ephemeral: true` and `images`), clearing G8 in
  `app/macos/Eye*.swift` to 0: `screenModel` (`eye.pointer` as `ModelRef`, get/set for EyeEngine.model), `screenIsOn`
  (O(1) `EyeEngine.isOn` check without re-reading `models.json`), `screenEngineReady`, `screenModelReady(_:)`,
  `installScreenEngine(progress:)`, `pullScreenModel(_:cancel:progress:)` (the panel/settings engine and model checks
  without naming EyeEngine), `unusable(_:model:need:personal:usage:broken:allow:)` (single unavailability check shared
  by EyeController and EyeCloud.unusable: missing account, school lock, required abilities, caller's feature rule, then
  CloudResolver.unusable), `plainPrefix(_:)` (Codex's shell/web off prefix for one-shot replies, so Eye needs no
  `.codex` constant) and `withTemporaryImage(_:prefix:name:_:)` (writes a 0600 PNG in a 0700 folder under
  `Answerer.chatDir` and removes both on return, keeping the path and file-mode rule in AIRuntime).
  `LocalScreenSession.stop()` also refreshes LocalWatch. Tested in testEye, testEyeCloudCLI (including direct
  EyeController.decideCloud/verifyCloud streaming and cancel checks), testEyeRecovery and testModelHubRun.
  A10 (2026-12-25) adds running a model through the hub, thin calls over the old paths (callers move in B and C):
  `ModelRequest` (Answerer.ask's arguments as one value plus `ephemeral`; here, not in AIModels, until RunConditions moves in
  D1), `ask(_:_:cancel:progress:)` for an account and `ask(_:_:cancel:)`/`stream(_:_:cancel:onText:)` for a `ModelRef` (a
  cloud account of the menu's list with the pick's model and effort, or the local AI with that model). An ephemeral request
  fails unlaunched when the model or the call would keep a transcript (provider trait, a session, Codex watched outside the
  screen; CLIAdapter.unlogged, internal). `encodeChat` (LocalChat.encode with `ModelTurn`s), `draw` (ImageEngine.draw with
  the ref's picture model; returns `ModelPicture`), `newPictures` (the CLI adapter's; CLIPictures.new stays until B),
  `sessions(_:)` → `SessionStore` (NativeSessions' `ask`, `turnMarker`, `directory`, plus B7's `pinnedAccount` and `reset`
  for one eligible account or room; nil when not eligible) and `ModelSession` (the opaque session a store's invoke hands to
  `ModelRequest.session`, so NativeSessionCall stays out of the hub's signatures; B3b's temporary `ModelSession.init(_:)`
  became internal again in B7 once chat sessions moved to the hub), `wholeAnswer` and `chromeTools` (the same names). `screenSession(_:)` →
  `ScreenModelSession` (`isOn`, `profile`, `start`, `stop`, `keyframe`, `delta`, `decide`, `checkpoint`, `restore`, `reset`)
  for an `eye:` model; its implementation `LocalScreenSession` (EyeEngine's values handed on as AIModels Screen* values)
  stays internal. F6 (2026-12-25): `score(_:question:fromCheckpoint:)` and `yesNo(_:fromCheckpoint:)` join the protocol
  (multiple choice on the held screen, nothing generated; Kamil K2), each with a public default in the protocol's own
  extension: `score` fails `unsupported` and `yesNo` is the score of "yes" against "no", so a session (or a test's fake)
  that cannot score says so and every scoring session answers yes/no the same way. LocalScreenSession posts
  `/eye/score`; its wire and words (`ScreenScoring`) stay internal (contract: fake engines; testEyeIntent: the reply). Tested in testModelHubRun (model_hub_run.swift: each call against its old path, fake_claude.py, pretend
  picture and Eye servers).
  B4 (2026-12-25, `ModelHubPictures.swift`) gives the chat this Mac's picture models through the hub, so AIChat names
  neither ImageEngine nor PictureSettings: `pick(.imageDraw)`/`pick(.imageEdit)` now answer with ImageEngine's choice
  (the role's model, else the catalog's first / one that edits; a gone pick falls back, never `.unavailable`, and one in
  `ask.skip` hands over to the next in the catalog's order; internal LocalResolver.picture; `info(ref)` of an `image:`
  model reads its manifest, not the whole ModelStore scan), `pictureModel(_:)` (that pick's model), `pictureModels` (the supported installed ones),
  `pictureModel(named:)`, `pictureModel(for:)`, `pictureOrder`, `startingPicture`, and `draw(_:edit:cancel:progress:steps:)`
  (ImageEngine.draw as the request says, for the chat's own requests; `draw(ref, …)` stays for a caller with a pick).
  The models window gets and deletes picture models through `catalog`, `install(_:cancel:progress:)` and `remove(_:)`
  (decision (a): DrawPanel and the window keep their screens; only `image:` refs, any other says why). The aliases
  `PictureModel` (= ImageEngine.Model), `PictureOptions` (= PictureSettings), `PictureOrder` (= ImageEngine.Order),
  `ModelCatalogEntry` (= ImageEngine.Entry) and `ModelPicture` (= AIModels.ModelPicture, which AIChat does not import)
  are the names features use now; the types become AIModels values under these names when the engine moves to AILocal
  (D2). Tested in testModelHubRun (each against ImageEngine's answer).
  B5a (2026-12-25, `ModelHubLocal.swift`) answers what Solo and Debate asked of this Mac's models, thin calls with the same
  answers, so those files name neither Illuminati, LocalModel, LocalHands, MLXCluster, LocalChat nor LocalStats:
  `isLocalAI` (Illuminati.isIt: the one entry for all local models; an old per-model entry left by an unsaved migration is
  local but not it, so `account.isLocal` would change who is picked), `localOn` (LocalModel.enabled), `localReady`
  (Illuminati.ready, for the local AI only), `localTools` (LocalHands.enabled, the AI's switch), `localFallback` (the last
  resort when every cloud account is out: the local AI, never a two-Mac MLX model, else the old entry in memory),
  `localModel(_:room:picked:hands:probe:unknown:)` → `LocalTurnModel` (`tier`, `tools`: Illuminati.resolve then
  LocalModel.tier and LocalHands.usable; `info(account).tier` reads no chat pick or room pin and never probes, so it is not
  the same size), `localSize` (LocalModel.tier of the entry as it is, the meeting's short speech), `localBudget` (turns and
  facts of LocalModel.budget) and `encodeChat(_:small:)` (LocalChat.encode with the small model's prompt).
  `AnswerStats` (= LocalStats) is the name features use for a reply's speed; the type becomes an AIModels value in D2.
  Tested in testModelHubLocal (model_hub_run.swift: each call against its old one).
  B5b (2026-12-25, same file) answers the rest of AIChat (ChatRecords, ChatWindow, Meeting, Peer, Discussion, the TODO
  crew): `pairEntry` (MLXCluster.isPair: an old two-Mac entry that starts only by name; `info(account).pair` reads the local
  AI's default model instead, so it is not the same), `localModelTitles` (the local AI's model ids and titles, no size
  measured), `localFit` with `LocalFit`/`LocalFitCheck`/`LocalFreeMemory`/`LocalPressure` (= Illuminati.checks and its
  values, the chat's model menu), `pairTwin(of:)` (Illuminati.twin), `peerMemory`/`peerName`/`refreshPeer(done:)` with
  `PeerMemory` (= MLXCluster.Memory, the other Mac's reading), `unloadLocalWhenIdle(busy:reopened:)`
  (LocalModel.unloadWhenIdle when the chat window closes), and the old-chat id reading `isOldLocalID`, `localID(oldID:)`,
  `localIDs(oldIDs:)` and `displayName(oldID:)` (Illuminati.isOld/alias/spec title). Tested in testModelHubLocal.
  B6 (2026-12-25, `ModelHubChat.swift`) answers the chat window's model and thinking chips, the phone page's and the
  local chip, so CloudModelPicker, ChatWindow, RemoteChats and LocalChip name neither CloudModels, CloudEffort, LocalGauge,
  LocalWatch, LocalModel nor Illuminati's members (`Illuminati.name`, a constant G8 allows, stays): `chatModel(_:)` and
  `setChatModel(_:_:)` (an account's own model, Settings by AI: a cloud account's CloudModels model and CloudEffort level
  in one `ModelRef.cloud`, the local AI's Illuminati.defaultModel with its own id for Auto; not a role, since one entry is
  one chat member; a ref of another account changes nothing, and an unchanged level is left as saved), `isModelName`
  (CloudModels.valid), `modelTitle` (choiceTitle), `modelListStatus` (catalogStatus), `canRefreshModels` (the list comes
  from the CLI: Codex, Gemini), `refreshModels(_:force:)`, `modelsChanged` (catalogChanged), `efforts(_:model:)`
  (CloudEffort.levels; no one account: the first five), `effortTitle`, and for the chip `localLoad(for:)` (localLoad when
  the model in memory is this entry's, LocalModel.Loaded.isFor), `localGPU`, `wantLocalGPU(_:by:)`, `watchLocalLoad(_:)`
  (a token that calls back before LocalWatch changes, so the chip redraws without naming it), `localTitle` (shortName ·
  engine) and `pinnedLocalTitle(room:)` (Illuminati.pin). The chat's own per-chat pick stays
  `ChatConfiguration.model/effort`. Tested in testModelHubChat.
  A12 (2026-12-26, `ModelHubChat.swift`): `modelListState(_:)` (CloudModels.catalogState, the same cases as
  `modelListStatus` as AIModels' `ModelListState`) for the models window's Cloud tab: orange only for signed out and
  restricted, no rows when the list was cleared. Tested in testModelHubChat.
  B7 (2026-12-25, `ModelHubChat.swift`, `ModelHubRun.swift`) clears the remaining G8 references in AIChat (0 left):
  `SessionStore.pinnedAccount(_:room:)`, `SessionStore.reset(_:)` and `SessionStore.ask(_:room:…)` (NativeSessions'
  pinnedAccount, reset and any-account ask—including its single `!persist`/`!eligible` fallback—through the hub's shared
  store, letting Discussion drop its own `NativeSessions`), `effortLevel(_:hard:harder:picked:model:)`
  (CloudEffort.level for CloudModels.model, used by `Discussion.notingEffort`), `paintsByDefault(_:)` (true for ChatGPT,
  which draws with its own image tool without picture-maker opt-in; Gemini is opt-in), `companyColorID(_:)` (the default
  brand preset id for `AIColors.brand`), and `companyAliases(_:)` (Korean/English names and misspellings for
  `Discussion.aiNames`). `AutoPick` stays in AIChat and keeps its explicit `usage: [String: AIUsage]` parameter (from
  `model.latestUsage`, so SwiftUI observation and isolated test fixtures stay reactive and uncoupled from global state)
  and `Account.isCloud` (avoiding `ModelHub.info` catalog lookups on every candidate check). Tested in testModelHubRun
  and testModelHubChat.
  B8 (2026-12-25, `ModelHubRun.swift`, `ModelHubLocal.swift`) answers App's feature wiring (AssistantApp, ToolHub),
  AIProjects and AIWorkspace, so G8 counts 0 there and in AIChatRecords: `webSearch(_:query:run:found:)` (the
  assistant's AI search, its body since 36/40; SearXNG search and fetch are no model and stay LocalWeb), `asksOutsideSandbox(_:)` (Codex's
  exec approval: an allowed command runs as the user, so AskUser asks each time and remembers nothing), `pairBusy(_:)`
  (LocalServer.isPairBlock: ProjectRun waits as for a busy folder), and the assistant's engine rules that were App's
  provider switch: `assistantEngine(_:listed:)` (Claude and Codex always, Gemini only with terminal and web off, local
  never; `listed`: the engines list also drops a Codex not installed), `assistantArguments(_:_:)` (Codex's
  `--ignore-user-config --ignore-rules` after `exec`) and `assistantPrefix(_:mcpOff:)` (Codex's prefix; `mcpOff` is
  CodexMCP's from AIIntegrations, which AIRuntime may not import). Tested in testModelHubRun and the tool hub tests.
  ModelHub local API v1 (2026-12-27, `ModelHubAPI.swift`, `ModelHubServer.swift`, `ModelHubServerOps.swift`):
  `ModelHubServer` exposes ModelHub over a `0700/0600` Unix domain socket (`modelhub.sock`) with persistent NDJSON
  framing so independent external apps (Eye of Providence, Skyfall, etc.) request model inference without sharing Swift
  modules or requiring AI Illuminati code changes. Public API: `ModelHubWire`, `ModelHubJSON`, `ModelHubRequest`,
  `ModelHubServerMessage`, `ModelHubErrorCode`, `ModelHubWireError`, the wire DTOs (`ModelRefDTO`, `ModelInfoDTO`,
  `ModelAccountDTO`, `ModelHubChoiceDTO`, `LocalLoadDTO`, `ScreenPointDTO`, `ScreenSizeDTO`, `ScreenRectDTO`,
  `ScreenProfileDTO`, `ScreenFeedDTO`, `ScreenAnswerDTO`, `ScreenScoreDTO`, `ScreenScoresDTO`, `ModelHubImageInput`,
  `ModelHubCropInput`), `ModelHubPeer`, `ModelHubPeerVerifier`, `KernelPeerVerifier` (`LOCAL_PEERTOKEN` + `SecCode`
  verification rejecting ad-hoc/unsigned/Apple CLI binaries), `ModelHubCrypto`, `ModelHubClientRecord`,
  `ModelHubAuthResult`, `ModelHubAuthorizer` (keeps approval policy and `SealedSettings` in App's `ModelHubApp.swift` so
  AIRuntime decides no permission), and `ModelHubServer` (dispatches `hello`, `cancel`, `status`, `models.list/refresh/pick`,
  `infer.warm/run/dropCaller`, `screen.session.*`, `screen.engine.install`, `screen.model.pull`, enforces server-only
  `RunConditions` with no tools/folders/web, blocks school accounts for screen calls, tags usage as `external:<clientId>`,
  and releases active cancellations, warm spares and local screen sessions on disconnect). Tested in `runtime_contract.swift`
  and `testModelHubAPI` (`model_hub_api.swift`).
- `CloudPick` (2026-12-22, `CloudPick.swift`: `Pick` (`account`, `model`, `effort`, init), `smallWords`, `smallModel`,
  `best`, `online`, `title`): the cheapest connected cloud model of each kind in the caller's order (Claude Haiku, a small
  ChatGPT model, Gemini Flash-Lite only while Google answers), moved down from AIChat's RouteJudge so Eye of Providence's
  cloud brain (App) and the chat's message judge pick the same way; who is allowed stays with each caller. `online` is
  the one NWPathMonitor both read. Tested in testRouteJudged (project_work.swift) and testEye.
- `EyeCloud` (2026-12-22, `CloudEye.swift`: `timeout`, `marks`, `most`, `allowed`, `pick`, `prompt`, `parse`, `parseAll`, `decide`): Eye's
  Auto brain. The App loop sends the whole screen of one step with its numbered controls and gets an `EyeEngine.Answer`
  back, so every check and card after it is the local model's. `allowed` is the privacy rule the App and its settings
  line share (personal Claude or Codex, the account's screen rule not off); `parse` reads the reply's JSON leniently
  (fences, strings for numbers, missing fields: an invalid wait); `decide` writes a 0600 picture in a 0700 folder, calls
  `Answerer.ask` without session or progress (Claude `--no-session-persistence`, Codex `--ephemeral`, usage kind `eye`)
  and removes it; its `wait` (default `timeout`, 2026-12-23) is shorter only in testEyeCloudCLI, which runs `decide` through a
  fake claude (tools/tests/fake_claude.py). The picture shrinking and the prompt's wording stay inside. Tested in testEye
  and testEyeCloudCLI. `most` and `parseAll` (2026-12-23, 5/9): the prompt lets one reply carry up to `most` (4) actions, one
  JSON line each, so sure steps on one screen share a call of about 7 s (Skyscanner's Safari, ⌘L, address, Return were
  four calls; with no line after open_app they can be two);
  `parseAll` reads them in order and cuts before a line that does not fit or a verb that must stand alone (done, ask,
  say, wait, point), while `parse` stays the first of them. Since 6/9 `decide` returns them all (never empty: an invalid
  wait when nothing fits) and the loop runs them in order. Public because the App's decideCloud and the tests read them.
  `decideStreaming` (2026-12-23, 7/9): `decide` through `Answerer.stream`, handing each finished line's answers on (a
  line up to its newline, read with the internal `parseAll(whole: false)`, which skips the one-object fallback so the lines
  given are always the start of the whole reply's); its result is every answer, the given ones first with their own
  `decodeMS` (when the line came). Codex answers whole. Public because the App's decideCloud calls it; testEyeCloudCLI's
  testEyeStreaming runs it through a fake claude that writes three lines 1.5 s apart.
  `EyeEngine.Answer.url` (2026-12-23, 8/9): the address of the prompt's `open_url` line (a website is never an app: a
  local run's `open_app "skyscanner"` found no app), read by the internal `web` (http or https only, https added when
  none, one word with a host; javascript:, file:, other schemes and spaces are an invalid wait), and `parseAll` cuts after
  it (a page loads). Public because the App's `LocalEyeBrain.answer` copies it into `EyeAnswer` (new `url`, defaulted
  nil in its public init so the local model's answers stay as they were). The local model has no open_url.
  `check`, `Reached` and `checkTimeout` (2026-12-23, 9/9): a `done` from the cloud model was believed at once; now the
  loop asks the same account and model once more with the settled screen and its own short prompt (goal, the done's text,
  answer `{"reached": true|false, "why": "..."}`), the picture under the same 0600/0700 rules (`decide` and `check` share
  the internal `send`). An unreadable reply is a failure, which the loop treats as done. Public because the App's
  verifyCloud calls it (`checkTimeout`, 20 s, is its default wait); testEyeCloudCLI's testEyeDoneCheck runs it through the
  fake claude.
  Eye's model menu (2026-12-24): `pick(accurate:consented:)` adds Auto · accurate (Claude Sonnet, then a mid ChatGPT
  model, `midWords`/`midModel`: Terra, else Sol; never CloudPick.best, which the chat's message judge shares) and the
  accounts the user agreed to; `unusable` is the one check the panel's menu, the settings card and every step of a picked
  model ask (removed, school, Gemini, screen off, a model that refused (`key`, `needsCredits`: Fable's "requires usage
  credits" reply, now a failure in the internal `send`), not in the list, offline, sign-in, no usage), sending nothing;
  `supports` keeps picture and voice models out; `entries` (`Entry`) and `excluded` are the menu's rows; `Tag`, `tag` and
  `benchNote` carry the 2026-12 bench (tags in the menu, numbers only in tooltips). Public because the App builds the
  menu and the choice from them. Tested in testEye (testEyeModelChoice).
  Split (2026-12-25, 25/40 = THREE_PART_PLAN C1): what Eye asks and how it reads the reply moved to AIIntegrations'
  `EyePrompt` and the bench to `EyeBench` (both below); `timeout`, `marks`, `most`, `prompt`, `parse`, `parseAll`, `Reached`,
  `checkTimeout`, `Tag`, `tag`, `benchNote` and `Entry.tag` are gone from here. AIIntegrations does not import AIRuntime, so
  until 27/40 removes them `decide`, `decideStreaming` and `check` take the prompt string and the reply's reader as
  arguments, generic in the answer they give (`lines`: the answers, never empty; `check`'s `read`: the verdict or nil;
  `fits`: whether a reply has an answer, so a "needs usage credits" reply without one is still a failure), and the png
  already shrunk; `decideStreaming` hands the raw text to `onText`. The App's EyeController passes EyePrompt's functions.
  What stays is every model's question (`allowed`, `supports`, `unusable`, `entries`, `excluded`, `key`, `needsCredits`,
  `pick`, `midModel`), which A9/12/40 absorbs into ModelHub.
  C2b (2026-12-25, 27/40): `decide`, `decideStreaming`, `check` and the internal `send` (with its `Answerer.chatDir`
  use) are removed now that Eye calls `ModelHub.stream`/`ask` directly; only the compatibility helpers above remain for
  existing hub/Eye parity tests and `CodexCLI.readsScreen`.
- `LocalStorage` (2026-12-05, `LocalStorage.swift`: `Kind`, `State`, `Entry`, `Backup`, `Status`, `Progress`, `MoveResult`,
  `status`, `ollamaMissingReason`, `hasOllamaManifests`, `ollamaOnDisk`, `usesVolume`, `restartOllamaIfNeeded`, `move`, `returnToInternal`,
  `deleteBackups`, `formatBytes`; `ollamaOnDisk` 2026-12-15: Settings → Accounts' installed list reads Ollama's models and sizes from
  the manifests while Ollama is off): the models window's storage card (show location/size/free space/backups, move to an external
  APFS/HFS+ folder, return to internal SSD, permanently delete `.bak-*` copies, guard `LocalModelStore.start`) and main
  (restart Ollama if a mount restores manifests after an empty start, unload models before an external model disk unmounts).
  Validation, copy, verification and test hooks stay internal.
- `LocalAgent` (2026-12-02, `LocalAgent.swift`: `run`, `http(address:)`, `Send`, `Tool`, `Output`, `Event`, `Limits`):
  the Illuminati loop (docs/LOCAL_AGENT_PLAN.md). The terminal command `tools/illuminati_agent` gives it the app's file
  bridge and the task's check; the app will give it ToolHub's tools (stage 5). The tools come from the caller, so Runtime
  still runs nothing and decides no permission. `Send` is public so a test or another server kind can stand in for the model.
  `hermesTools(folder:bridge:)`, `Bridge`, `codingBrief(folder:check:)` (2026-12-02, stage 2): the model sees Hermes's tool
  names and brief, which Qwen's hermes-adapted models were trained on; `Bridge` is one call of the app's file bridge by its
  own name (the terminal command's workspace_mcp, later ToolHub), so the same table serves both and the bridge stays as it is.
  `Tool.aliases`, `Event.compacted`, `Limits.contextTokens`, `Limits.sameFailures` (2026-12-02, stages 3 and 4): the other
  names a small model calls a tool by are the caller's to give (run_check's `check`, `run_tests`), the caller shows when a
  long run was folded, and sets the context its model has and when one failing tool on one file ends the run.
- `LocalHands` (2026-12-02, stage 5, `LocalHands.swift`: `enabled`, `set`, `Tools` with its fields and init, `sendForTests`) and
  `RunConditions.hands`: Settings by AI's "Hands" switch per local account (UserDefaults, off by default, like
  `LocalThinking`), and the tools of one answer the app opens (`RunConditionsApp.swift`: AIWorkspace's file bridge on the
  answer's folders, so the folder rules, backup and Undo stay the CLIs'). Answerer runs the loop only when both are there;
  the chat side reads `enabled` to let a local model lead a local-ok TODO (AIChat's crew). `sendForTests` stands in for the
  model in runtime_contract and the app's test, like `Answerer.toolForTests`. `ollamaSend(model:context:)`: the app's way to
  Ollama for the loop (/api/chat with num_ctx), so the terminal command's benchmark (`--api ollama`) runs the same path.
  `hands` takes the answer's cancellation, so Stop also ends the file bridge's process.
  `LocalAgent.shortBrief(folder:check:)` (stage 7): the short brief the app's hands use (better than Hermes's long one on
  the benchmark); public so the terminal command's `--style hermes-short` measures the same words.
- `LocalWeb` (2026-12-03, stage 8, `LocalWeb.swift`: `fetch`, `search`, `loadForTests`) and `SearXNG` (`address`, `ensure`,
  `stop`): a local model has no CLI that searches, so the web for its loop lives with the other local runners; the app
  decides per answer whether to offer it (Settings by AI → web, as for the CLIs) and calls these by tool name, falling
  back to a cloud AI's search while SearXNG is not ready. `loadForTests` stands in for the network, like `sendForTests`;
  `resolveForTests` (2026-12-03) for the resolver, since every web_fetch hop refuses a host with a loopback, private,
  CGNAT (Tailscale), link-local or ULA address (PaperFetch's rules, kept in Runtime because it cannot import Integrations).
  `fetch(follow:)` and `search(found:)` (2026-12-16, 비서 웹 3/8): the assistant's web in the App's ToolHub judges
  every redirect's next address again (AssistantPolicy.fetchVerdict) before it is asked, numbers results by the turn's
  sources and records their addresses as search evidence in the turn's ledger; both default to the old behavior.
  `RunConditions.searchOnly` with `aiSearch` (2026-12-16, 비서 웹 4/8; 36/40 removed public `LocalWeb.aiSearch`: its body is
  `ModelHub.webSearch`, which already was its only caller, so local code does not ask a cloud account): the
  assistant's search when SearXNG does not answer, by one account's own search with nothing but the query in its prompt;
  `searchOnly` keeps that call from reading pages (Claude WebSearch alone without CLAUDE.md, Codex web_search="cached" and
  no shell), since a page read would carry the query to any address. The reply is read back into `search`'s shape, so its
  URLs reach the turn's ledger the same way. The App keeps choosing accounts and the daily limit.
  `LocalHands.usable` (2026-12-03): hands on and a model not known to refuse tools (Ollama's capabilities, else one
  whose first loop request failed over tools, kept as `Spec.tools`), so the chat's short prompt promises tools and web
  only when the loop will run.
  Also stage 8: `LocalAgent.Limits.todoList` (the loop's own todo_list, kept through folding; the caller turns it on),
  `hermesTools(folder:checks:bridge:)` (`checks`: the caller's bridge offers check_syntax, run after each edit) and
  `LocalHands.Tools.listed` with the init's `listed:` (the bridge's tool list, the catalog tool_search shows, so the app's
  other tools reach the loop without each becoming a schema).
- `Illuminati` (2026-12-03, `LocalIlluminati.swift`, docs/ILLUMINATI_PLAN.md): the models on this Mac as one AI. The account
  (`id`, `name`, `account`, `isIt`) is what the chat side ranks, meets and labels like Claude, ChatGPT and Gemini; its models
  (`Spec` with `id`/`model`/`title`/`server`/`serverCommand`, `models`, `add`, `remove`, `spec(_:)`, `spec(id:)`) are the
  models window's list (App) and the chat's model menu (AIChat). `resolve(_:room:picked:need:)` with `Need` picks one
  answer's model (Answerer does it for every answer; the chat calls it first only to build a prompt that fits the model);
  `ready` says whether the app may hand it work by itself (AutoPick, meetings, ask_ai); `pin`/`setPin` are the model a
  chat keeps (the title bar chip; the app start keeps an old chat's model). `alias`/`isOld` read ids saved before (AIChat's
  chats, AIProjects' TODOs); `migrate`, `migrateSettings`, `importedOff`/`importedOffKey`/`clearImportedOff`,
  `defaultModel`: the app start moves the old list once, and Settings by AI shows what came over off and the model pick.
  Picking by memory (`choose`, `Room`, `needGB`) stays internal. `RunConditions.room` with `picking(model:effort:room:)`:
  the chat or TODO whose model stays. `CloudModels.Choice.init`: the chat's model menu lists Illuminati's models.
  2026-12-05: `checks()` with `Check` (`need`, `fit`, `here`, `peer`, `loaded`), `Fit` and `Free` (`free`, `limit`): the chat's
  model menu (AIChat) shows each model's need and whether it fits now before anyone asks, judged as the MLX helper and Ollama
  judge a model picked by hand; reading memory and the rules stay here. `twin(_:)`: the menu marks a one-Mac model whose
  two-Mac entry answers when it does not fit here (Answerer tries it first, for a hand pick only). `MLXCluster.peerMemorySeen` and
  `refreshPeer(done:)`: the other Mac's memory from the last full status, tried again at most once a minute while paired
  (or set up over ssh), forgotten when the other Mac no longer answers. `Memory.pressure`: the other Mac's memory pressure,
  so the menu judges it as the helper does.
  2026-12-07: `Fit.tight(_:)` carries how many GB of other apps a model picked by hand pushes out, and `checks()` gives the
  memory pressure itself (critical refuses, warn no longer does for a hand-picked MLX model): the menu says both.
  `Memory.wiredGb`: the other Mac's wired memory, so the menu judges a pushed start there as its helper does (nil: an
  older helper, the old rule).
- The local model gauge (2026-12-01, `LocalGauge.swift`): `LocalGauge` (`Pressure`, `Memory` with `total`/`used`/`model`/
  `swap`/`pressure`/`others`/`free`, `memory(model:)`, `gpu()`, `gb`, `wholeGB`, `minutesLeft`) and `LocalWatch` (`shared`,
  `Sample`, the published `loaded`/`memory`/`peer`/`peerFailed`/`answering`/`gpu`, `enabled`, `start`, `refresh`, `refreshPeer`,
  `wantGPU(_:by:)`): one reader for the usage panel's block (App, LocalHUD.swift, memory only) and
  the chat's title bar chip (AIChat, LocalChip.swift, the GPU only there). Reading memory, the GPU (IOKit) and the other
  Mac's memory (the helper's `peer-usage`) stays here; the screens only show it. `LocalModel.Loaded` became `Equatable`
  with `server`/`mlx`/`pair`/`account`, `engine` and `isFor(_:)`, `LocalModel.engine(_:)`, `shortName(_:)` and
  `answering`: the menu's one Local section tags each entry with its engine (Ollama, MLX, MLX ×2, Server) and marks the
  one in memory, and the chat finds whether its model is the loaded one, without either knowing how entries are made.
- `AIUsage`, `UsageWindow` (fields, `left`, `leftNow`; no public inits: only the module makes readings; `checkedAt` is
  readable (`internal(set)`) so AutoPick can keep the 10% bar for a reading 30 minutes old or older),
  `CodexUsage`/`ClaudeUsage`/`GeminiUsage` (`read`, `forget`; `CodexUsage.binary` for the Codex login): the menu.
  `GeminiUsage.googleReachable`: AIChat's message judge (Route.swift) takes Gemini only while Google answers, so agy never
  opens a browser sign-in for a routing call (2026-12-22).
- `TokenLedger.read` → `TokenReport` (`entries`, `folders`, `readAt`), `TokenEntry` (fields, `init`, `Origin`, `Source`), `TokenFolder` (fields), `TokenCounts` (the four counts, `reasoning`, `init`, `fresh`, `total`, `isEmpty`, `+`, `+=`): the Usage window (App, TokenStats.swift) groups the sums by period, account, model, project, chat, session, Mac and source, so the sums and their counts are public values with inits (its test builds them); reading the logs stays in the module. `TokenFolder` tells the window "no log" from "nothing used" (files, compressed, unreadable, deleted, older format, first and last).
- `TokenLedger.recordApp`: Answerer records the calls that leave no log itself; it is public for runtime_contract's check of the CLI replies it reads. `RunConditions.usageKind`/`tagged(_:)`: the chat side says what a call is for (routing, meeting, attachment, picture, ask_ai, space) without the runtime knowing those features.
- `TokenLedger.projectRoot`: a Git worktree's or subfolder's repository, the filesystem rule the window groups projects by. `TokenLedger.together`: every Mac's sums with a session copied between Macs counted once (the rule is the ledger's, the window only shows it).
- `TokenSync` (`exchange`, `cached`, `removeMine`), `TokenDevice` (fields, `init` for the window's test): the window adds up every Mac. The app names this Mac's sums by account (`TokenEntry.accountName`; account ids differ on each Mac, so the same provider and name is the same account) and passes the folder and id of chats from other Macs (AIChat's DeviceSync, which the module cannot import); writing this Mac's file and reading the others' whole stays in the module.

### AIWorkspace (`app/modules/AIWorkspace/`: Workspace, WorkspaceBackup, AutoGuard, Tools, DiskUsage, FileBridge, LocalShell)

O3 test hook: the bundled Python bridge accepts `AI_ILLUMINATI_TEST_BRIDGE_TIMEOUT` (finite, positive seconds) for
its ordinary named-tool socket limit. `testProjectWork` uses 1 second only in its child bridge and delays the command
2 seconds, preserving the long-command exemption check. Defaults remain 15 seconds (ordinary), 3610 (long tools),
125 (outside MCP and other slow tools). Invalid values and tool inventory requests keep 15 seconds. No Swift public name is
added, so `docs/api` snapshots stay unchanged and S1 still checks them. `test_workspace_mcp.py` checks the override,
inventory, invalid values and default; the app test checks the real bridge and app socket together.

What an AI may do in a chat's linked folders and how its writes can be undone. Depends on `AIAccounts` (where the data
lives, `Account`), `AILocalization` (level titles) and `AIRuntime` (`DebateCancellation` for reads, `NativeSessions.directory`
for the document cache, `GeminiLinks` for agy's note). It names nothing above it: the app hands it the tool gateway
(`WorkspaceTools`, W0) and runs the tools itself (`RunConditions.app` in `RunConditionsApp.swift`).
Other owners since C1/I: MaterialReader and Discussion's workspace actions are AIChat's; ProjectProcess and project work
are AIProjects'; ToolHub and the Settings backup UI stay App. Providers live with Chat/Projects or the three App conformances.

| Promise | Users (files) | Module test (`workspace_contract.swift`) | User tests |
|---|---|---|---|
| Folder rules per CLI and level: view reads only (Claude `Read,Grep,Glob`, `dontAsk`, `--restricted`; Codex `read-only`, no shell, no web), only the chat's own folder editable in view, write/execute after a backup, execute in the sandbox writing only in the linked folders, a project's Git data denied, Claude's sandbox reaching `SandboxDomains` without a card | RunConditionsApp (`arguments`), every caller of `Answerer.ask` with a workspace | "view: Claude reads only", "Codex read only", "only the chat's own folder", "writing without a backup is refused", "execute: …", "the project's Git data is denied", "Claude's sandbox gets the default domains", "defaults, the user's, then remembered domains" | `run_conditions.swift` (golden file, every kind), mode2 "explicit resume sandbox, linked write roots …", testProjectWork |
| Full access (project work full auto, or `fullAccess`): every tool, no prompts, AutoGuard's denied Claude commands and environment, and no process sandbox (since 2026-12-04: inside any Seatbelt profile brew cask, nested sandboxes and setuid tools such as sudo fail). The CLI's file tools and the filesystem bridge still deny writes to skills, memory, app-managed project stores, knowledge state and the selected sync folder's `knowledge/`; a shell command can write them. App-hosted MCP writes and the chat folder remain available | RunConditionsApp (`protectKnowledge`), ToolHub | "full access denies exactly AutoGuard's commands", "full access runs without a process sandbox" | `run_conditions.swift` (three providers, linked and unlinked projects), testFullAuto, testSkillSave, testMemory |
| AutoGuard's environment: no credential helper, prompt, SSH key, SSH agent or GitHub token, an empty GitHub CLI login, and a `security` shim (0700). Full auto and guarded app commands add the `git` and `rm` shims | RunConditionsApp (full access and member Claude/Codex card mode with Terminal enabled), ProjectWork `ProjectProcess.run(guarded:)`, JobLink | environment checks, "the git shim refuses …", "the security shim refuses …", rm keeps temporary-file and `-f` semantics | testFullAuto, `workspace_contract.swift`, `run_conditions.swift`, testAskUser, testJobs |
| The bridge's manifest: 0600, folders and level, the backup. `WorkspaceBinding.offersChatTools` lets the bridge and the skill prompt use the same tool availability check (plain chat, project work, a side AI). The manifest names the gateway when it answers | RunConditionsApp, ToolHub `workspaceLink` | "the manifest is private", "the gateway is not asked …", "a chat with tools gets the gateway", "a side AI …", "no gateway running …" | `run_conditions.swift` (manifests in the golden file), mode2 "AI Face as a server the user adds", testAskAI |
| Backup before writes: refuses overlapping folders or one holding the backups; lists what the answer added, changed, deleted; Undo puts back exactly that, once, and refuses (writing nothing) after a later change; a deleted chat's backups go | Solo, ProjectChat, Collaboration (`begin`, `finish`), Attachments (`restore`), Discussion (`purgeRoom`, `finishLeftOpen` at launch), Peer, ProjectWork (`stamps`) | "the backup lists what changed", "a backup left open is finished later", "Undo puts back …", "an Undo runs once", "a refused Undo writes nothing", "nested folders …", "a deleted chat's backups go" | mode2 "backup, actual add/edit/delete list, conflict refusal and exact hash undo", "backup by size and time, cloud-only …", "chat delete removes only its sessions, … backups and git marker" |
| Clean-up of old backups (age, count, restored, a deleted chat's after a day, in use and newest kept); it tells a deleted chat by `supportDir/chats`, the app's `ChatStore.dir` | Settings (`cleanUp`, `Policy`), main (`startAutomaticCleanUp`), every `finish` | none (needs aged folders) | mode2 "backups keep changed files only, … cleanup by age/count/restored/deleted chat …" (and `WorkspaceBackup.chats == ChatStore.dir`) |
| Save format: a chat's `workspace` (`WorkspaceBinding`, `WorkspaceRoot`, `ProjectBinding`, levels, `ToolOrigin`) and a backup's `complete.json` keep their keys; absent fields left out; older ones read | Discussion (chats/*.json), Todo (lists), ProjectWork, every `load` | "a chat's workspace keeps its saved keys" (golden), "an older workspace reads", "an older backup reads", "complete.json is private" | mode2 "legacy decoding", testTodoStore (saved and read back) |
| Errors: an NSError (domain `Materials`, code 1, the same texts) the callers show as they are | Solo, ProjectChat, Attachments (notes) | "the refusal names the backup" | mode2 conflict refusal |
| Disk sizes: lstat blocks, links not followed, a hard link once across calls with one `seen` | ChatStorage (`report`), clean-up (`bytes`) | "a hard link counts once", "… not counted again across calls", "a missing path counts as unreadable" | mode2 "storage by chat, …, hard links once" |
| Tool gateway's types: `ToolProvider.tools(context:)` defaults to `tools()`; `ToolContext` carries the room, roots, run, asker, turn, origin and the per-answer skill edit permission from `WorkspaceBinding.allowsSkillEdits` | ToolHub and the 15 providers | none (types) | mode2 tool tests (ask_ai, meetings, chat tools, memory, outside MCP) |
| Screen viewing: the bridge without a workspace exposes only the app's two screen tools. Workspace chats retain their file tools, including the built-in chat and Spaces folders. The screen grant ends with the answer. Runs with the grant bypass native transcript and raw CLI log storage while preserving the previous session for later resumption. | RunConditionsApp, ToolHub, Answerer | `test_workspace_mcp.py` (image and scale relay, refused file call) | `testRunConditions` (account rule, launch arguments, workspace manifest, expiry, attachments), mode2 (session resumption) |

Public names and why (everything else stays internal: `AutoGuard` whole, `WorkspaceError`, `WorkspaceInvocation.prepare`/
`readOnly`/`backupPath`/`executionFolders`, `WorkspaceBackup.run`/`survey`/`copyTree`/`trim`/`protect`/`chats`/`keepPerChat`/
`prune`/`cleanUpSoon`, `Stamp.digest`):
- Stored values the chat and project work keep (save format above): `WorkspaceBinding` (its fields, `isFullAuto`,
  `fullAccessActive`, `inventory`, `description`: the folder list the AI is told), `WorkspaceRoot`, `ProjectBinding` (fields,
  `isFolderless`, `isDocuments`, `linkedRoots`, `documentsKind`, `protectedPaths`), `WorkspaceLevel` (`offered`, `title`: the
  level menu), `ToolOrigin`, `WorkspaceChange` (shown under an answer). Explicit public inits where Swift's memberwise ones
  are internal (all of these, `WorkspaceInvocation`, `ToolContext`, `WorkspaceToolLink`, `Policy`, `DiskUsage.Size`).
- `WorkspaceInvocation` (`binding`, `room`, `account`, `resources`, `arguments`, `readRequests`; `readOnly`, `backupPath` and
  `level` only through the init): the
  app builds one per answer and turns it into the tool's start (`RunConditions.app`). `readsOnly` (2026-12-04): opinion
  mode, so the app's answer to Claude's permission question refuses file edits there. In opinion mode a member Claude also
  gets Bash in a sandbox that writes only its own folders: every other linked folder goes into `denyWrite` (Claude's sandbox
  may write each `--add-dir` folder, measured 2.1.300), and with an own folder inside another linked one it gets no Bash.
  `allowRules` (2026-12-04): the rules the user allowed on Claude's own cards for this chat or project (AIProjects'
  `PermissionRules`, which this module cannot import, so the app sets them per call), written as Claude's
  `permissions.allow` beside the deny rules (deny wins: knowledge and Git data stay closed); a command rule only with
  Bash, a domain rule only with the AI's web. Checked in workspace_contract.
  `closedReads` (2026-12-06): paths this AI may not read, set by the app per call (AIChat's `Enterprise.closedReads`):
  Claude's `Read(...)` deny rules in every mode and its sandbox `denyRead`, the local shell's `closed`. Codex, agy and a
  full-access shell have no read rule, so `memory/enterprise.json`, Enterprise chat records and CLI sessions stay plain
  on disk (user decision 2026-12-06: file separation, app gates and `closedReads`, without Keychain encryption; see
  docs/ENTERPRISE_RECORDS_PLAN.md).
  `codexFullAccessBlocked` lets the app detect when managed policy requires a card-mode launch for full auto
  with the terminal enabled. This fallback attaches a permission handler if the auto-approval timer is active
  at launch and checks the timer again for each new request. Turning on the timer mid-answer first enables
  approvals for the next answer if it started without the handler. With the terminal off, the existing
  card-mode rules govern approval.
  `codexApprovalPolicyForRequests` lets the app pass an allowed asking policy to AIRuntime, or disable
  requests when the managed requirements allow none. The app and the launch arguments use the same
  managed policy for each answer. Checked in run_conditions, workspace_contract and runtime_contract.
  Per-AI `AICapability.userSettings` (2026-12-04, internal `ClaudeUserSettings`): off by default and locked off for
  Enterprise accounts. When on for a personal Claude account, `arguments` reads `AccountStore.home/.claude/settings.json`
  (`hooks` unless `disableAllHooks: true`, `permissions.allow`, `permissions.deny`) and `AccountStore.home/.claude.json`
  (top-level `mcpServers`, never overwriting `"illuminati"`) and merges them into `--settings` and a `0600` session file
  passed to `--mcp-config` (so MCP `headers`/`env` secrets stay out of argv) while keeping `--setting-sources ""`,
  `--strict-mcp-config` and (outside full access) `--restricted`. Outside full access, file-write rules (`Edit`/`Write`/
  `NotebookEdit`/`MultiEdit` and non-MCP wildcards) are stripped from user `allow` so nested read-only parent folders stay
  protected; personal MCP tools are not added to `--allowedTools` (since 2026-12-04's review): the user's own `allow` rules
  let them run, the rest asks on the card in an answer with progress (`manual`) or is refused (`dontAsk`), and user
  `permissions.deny` still wins. Only the AI's own answers (origin member) read the user's settings: one that was asked,
  a side answer or a meeting member gets none of them. Answerer removes the `claude-mcp-<id>.json` file when the call ends. Measured on Claude Code 2.1.300:
  `--setting-sources user` reads `$CLAUDE_CONFIG_DIR` instead of `~/.claude`, is ignored under `--restricted`, and imports
  `env.ANTHROPIC_API_KEY` from `settings.json`; explicit merging works for every Claude account folder, runs hooks and
  allow rules and personal MCPs under `--restricted`, keeps file-tool confinement, never leaks API keys or user
  `sandbox.enabled: false`, and keeps app `permissions.deny` (knowledge, Git data, read-only linked folders) and
  `--disallowedTools` winning over user `allow`. Checked in workspace_contract and run_conditions.
- `SandboxDomains` (2026-12-04: `defaults`, `user`, `domain(_:)`): the hosts Claude's sandbox (view and execute, not full
  access) reaches without a "Network access" card, written as `sandbox.network.allowedDomains` (measured with 2.1.300: a
  listed host gets 200 with no `SandboxNetworkAccess` question, example.com still asks; `*.host` covers its subdomains, not
  the host itself). The defaults are package registries and Git hosts (pip, brew, npm, conda, git clone), including
  `pkg-containers.githubusercontent.com` where ghcr.io redirects brew bottles (measured: without it, that host asks); `user`
  is the list the user edits in Settings by AI › every AI (UserDefaults `sandboxAllowedDomains`, cleaned by `domain`, which
  reads a pasted URL's real host, never its login or port, and checks `*.host` on its own; each once);
  the remembered `WebFetch(domain:…)` rules the call already allows are added after them without duplicates. A folder
  rule, so it lives here; Codex keeps its network off (a later step). Checked in workspace_contract.
- `WorkspaceInvocation.protectKnowledge(syncFolder:)` lets the app supply the selected sync folder from AIChat (it
  returns no wrapper: full access runs unsandboxed so `brew install --cask`, `sudo` and tools with their own sandbox work). When a workspace permits edits, Claude and agy deny knowledge writes in their file tools and
  the workspace bridge enforces the same paths. Claude execute adds `sandbox.filesystem.denyWrite` for Bash. Skill and
  memory MCP calls still go to the app.
  [Claude sandbox settings](https://code.claude.com/docs/en/sandboxing), [agy permission rules](https://antigravity.google/docs/cli-permissions).
- `DeviceSync.configuredFolder` gives RunConditionsApp the persisted sync folder for CLI launch setup on a worker
  thread, without reading DeviceSync's published settings.
- Codex's legacy `workspace-write` mode (including the managed fallback) has no per-path shell write deny. It keeps
  its existing sandbox and writable roots. [Codex permissions](https://developers.openai.com/codex/permissions).
- Personal and managed sandbox settings of the CLIs stay in force; a Codex workspace that forbids full access keeps
  `workspace-write`.
- The app launches registered `project_run` commands outside the CLI's sandbox.
- `WorkspaceTools`, `WorkspaceToolLink` (init only): how the app gives its gateway (W0).
- `WorkspaceFileBridge` (2026-12-02, `FileBridge.swift`: `init(command:arguments:cancellation:cleanup:)`, `listed`, `offered`,
  `call`, `close`), `WorkspaceInvocation.fileBridge(in:tools:cancellation:)` and `writes`: a local model with hands (AIRuntime's
  `LocalHands`) calls workspace_mcp.py tool by tool, started from the same manifest `prepare` writes for the CLIs, so the
  rules stay in one place; `writes` tells the app whether to offer patch and write_file at all. The terminal command
  `tools/illuminati_agent` starts the same class with its own one-folder manifest.
- `LocalShell` (2026-12-03, stage 8, `LocalShell.swift`: `Setup` with its fields and init, `run`, `syntax`),
  `WorkspaceInvocation.localShell` and `FileFinder` (`find`, `list`, `spotlight`): a local model's terminal, syntax check
  and file finding. Where a command may write, whether it reaches the network and which folders a search may enter are
  folder rules, so they are decided here (the same level and terminal switch as the CLIs' shell); the loop in AIRuntime
  only sees the results and the app adds Full Auto's guards to the environment.
- `WorkspaceBackup` (`begin`, `finish`, `finishLeftOpen` (since 2026-11-16: a backup whose answer never ended, the app quit,
  finished at the next launch so its changes list and Undo works; Discussion `recoverInterrupted`), `restore`, `load`, `purgeRoom`, `stamps`, `digest`, `base`, `directory`, `roots`,
  `before`, `changes`, `cloud`, `Stamp.kind`, `cleanUp`, `Policy` (`days`, `perChat`, `standard`, `current`),
  `CleanUpResult` (`removed`, `trimmed`, `bytes`), `startAutomaticCleanUp`; `after`, `restored`, `trimmed` stay inside): the answer's
  backup and Undo (Solo, ProjectChat, Collaboration, Attachments), project review (`stamps`), the Settings backup section.
  `stamps(_:skip:)` (2026-12-05): project_run's check after approval leaves .git's insides unread, since other work trees'
  git adds and removes lock files there while it is read.
- `FullAutoGuard.credentialsOff`: RunConditionsApp strips inherited Git/GitHub credentials from Claude and Codex card
  shells while leaving their Git and rm commands available under the CLI's approval rules. It also puts the Keychain shim
  on PATH. `FullAutoGuard.environment` adds the Git and rm shims to that same environment for full auto and guarded app
  commands. `FullAutoGuard.guardedLoginArguments` reapplies those settings and the shim order after zsh login startup for
  AskLink and JobLink. `FullAutoGuard.codexEnvironment` gives RunConditionsApp a Codex zsh startup that loads the user's
  toolchain inside the Codex shell and reapplies the credential settings in both card mode and full auto. AutoGuard
  stays internal, including its shims and Claude's full-access deny list. The app's deferred push uses its own environment.
- `ToolProvider`, `ToolContext`: the gateway's types, here so later modules (Projects, Chat) can offer tools without
  naming the app; `ToolHub` itself (the socket, the provider list and its order) stays in the app.
- `WorkspaceBinding.consulted`, `.side`, `opinion(chatFolder:)`, `meeting(folder:)` (C0): what another AI of a chat may
  see of an answer's folders (ask_ai and the review, a side answer, an opinion, a meeting's members). Folder rules, so they
  live here; they were `Discussion.peerView`/`sideView`, `Route.opinionView` and part of `prepareMeeting` (those forward).
- `DiskUsage` (`of`, `Size` and its fields and `+`, `FileID`): clean-up counts what it frees and ChatStorage each chat's
  parts; it was `ChatStorage.size`, a chat file, which Workspace may not name (`ChatStorage.Size`/`FileID`/`size(of:)` now
  forward to it).

### AIProjects (`app/modules/AIProjects/`: ProjectWork, Todo, ProjectInfo, ProjectCreator)
A chat's linked project and what an AI may do in it: Git commands with fixed arguments (`ProjectProcess`), the repository
lock across chats and app instances (`ProjectWork.acquire`/`release`), the approval cards (`ProjectCenter`), a project turn's
capabilities (`ProjectRun`: generations, deadlines, checkpoint, plan), the TODO board (`TodoStore`, todos.json) and its
scheduler (`TodoScheduler`), project info (project-info.json, `ProjectRules`), new projects (`ProjectCreator`), and five tool
providers: `GitLink`, `PlanLink`, `TaskLink`, `TodoAddLink`, `ProjectMakerLink`. Depends on `AIAccounts`, `AILocalization`,
`AIRuntime` (`DebateCancellation`) and `AIWorkspace` (`ProjectBinding`, `WorkspaceBinding`, `WorkspaceBackup.stamps`,
`FullAutoGuard`, `ToolProvider`/`ToolContext`). It names no chat type (P0): the scheduler works through `TodoChats`, the
tools read chats as `ProjectChatSummary` values (`ProjectChats.list`), and ToolHub hands in how a run's tool sessions end
(`ProjectWork.revokeTools`). It decides commits, pushes and every TODO state change (retry, needs the user, review, the next
start, the lock's release); the chat side makes the chat, picks the crew by usage and lock, sends, and says how it ended.
Chat-side files are AIChat's since C1: `ProjectChat.swift` (approval views; `extension Discussion` with `runProjectSolo`, linking, moving a chat),
`ProjectCreate.swift` (`extension Discussion`: `addProjectChat`, disconnecting a folder, the menus), `TodoChatsApp.swift`
(Discussion as `TodoChats`, the crew by `AutoPick`/`Enterprise.permits`, `TodoScheduler.noCrew`, the photo import),
`SidebarProjects.swift` and `ProjectSnapshot` (Peer.swift, the review).
TODO usage bar: `AutoPick.need(window:kind:purpose:now:checkedAt:)` (Solo.swift) is the one rule for how much must be left. For `.todo` it lowers the weekly bar to min(10, max(3, 5 × days to the reset)) and the five-hour bar to 3 in its last hour; for `.chat` (plain and project chats, `Peer.pick`) it stays `AutoPick.threshold` (10); never above 10, and no reset time, a reset already past or a reading `staleAfter` (30 min) old gives 10. `AutoPick.surplus` (the smaller of the two left − bar) orders the TODO crew (`todoCrew`, a tie by weekly left); `choose` keeps its order by weekly left so chats pick as before; `todoBar` gives `TodoScheduler.noCrew` the lowest bar of the able accounts for the waiting text (Discussion's `noCrew`, also on the board). Tests: todo_work `testTodoUsageBar`, `testTodoCrew`; mode2 "plain chat (auto pick 10% …)". App keeps `TodoBoard.swift`, `ProjectInfoView.swift`,
`GitBranches.swift`, `ApprovalAlerts.swift`, `ToolHub` with the 15 providers in their order.

| Promise | Users (files) | Module test (`projects_contract.swift`) | User tests |
|---|---|---|---|
| TODO order: an error is counted and noted and the TODO is ready again, retried in the same chat before a TODO after it; a busy repository (`isBusy`) is not counted; after `maxAttempts` retries the user decides; every list is in order and its `RunMode` says what holds the next TODO: a result to check only `checkEach`, a question or failure every mode until the TODO is parked (`TodoItem.parked`, passed in order), while an "after" link to it waits, parked or not; a report becomes the check only when the chat ended; the next TODO starts only once the repository lock is let go, woken by `.projectReleased` (no tick) | TodoChatsApp (Discussion), main (start, quit), TodoBoard | "an error is counted and noted", "nothing starts while the repository is held", "the release starts the retry first", "a busy repository does not count", "after 2 retries the user decides", "B waits while A needs the user", "a parked question does not hold B", "the lock's release starts the next TODO" | todo_work `testTodoOrder` (through Discussion: A, its retry, then B, each start after a release, no tick), `testTodoScheduler` (retries, no report, report final at the end, busy chat waits) |
| Stand-in answer, delegation and parking by `RunMode` (`TodoList.mode`; a file without it, whatever its old `waitForDone`/`sequential`/`standIn`, reads `aiThenPark`, and only `mode` is written): `checkEach` and `stopOnIssue` never answer for the user; `aiThenPark`: a question or failure (failed retries and no report too, with a brief asking for a fix) unanswered for `standInDelay` (15 min) goes to another AI than the lead through `TodoChats.standIn`; its answer (`ANSWER:`) makes the TODO ready with a note `by` that AI (`aiHelped` += 1), a decline parks it at once, and still waiting `parkDelay` (30 min) or stuck again after an AI's help (`aiHelped` > 0) it is parked (`TodoStore.park`, `parkDue`); `auto`: a failure is parked at once, a question gets the stand-in at 15 min and the app's delegation at `autoAnswerDelay` (30 min; at once when asked again after an AI's answer) (`delegateAnswer`: the recommended answer or its own call, no push/release/publish/delete/accounts/secrets/money, check the current state first) with a note `by` "앱 자동 위임", stopping a stand-in still running, and a failure after the delegation is parked; the card's 알아서 해 delegates at once ("사용자 위임"); parked keeps the question (the user may answer later), is lifted by an answer, a retry, done, cancel or a new question, and its next attempt is told to check the current state first (`wasParked`); all timed from `stateSince`, so a restart keeps them; once each per question (`standIns` 0/1/2, a new question starts at 0); `aiHelped` cleared by the user's answer, check or done; asked again right after a delegation (`delegated`): the recommended answers go on once, then the question is failed; a late answer, delegation or park is checked again in the save (`needsYou`, the same `TodoQuestion.id`, the list's mode still allows it); the ask still running is cancelled (`token`) once the user answers, the TODO moves on, is parked, stopped or marked done, or asks again; a failed ask is retried after `standInDelay` for that question only; nothing while the user wrote in the TODO's chat since the question (`TodoChats.userWrote`); Pause holds what is answered or passed; the card shows "another AI is answering" while it runs (`TodoScheduler.standingIn`), the minutes to each next step, or the parked badge; an answered TODO goes back in board order | TodoChatsApp (`Peer.pick`, read-only `peerView`, `userWrote`: turns, queued and steering messages), TodoBoard (mode menu) | none | todo_work `testTodoStandIn`, `testTodoRunModes`, `testTodoReadyOrder` |
| Chat messages: a message in a TODO's own chat while it does not run goes to the TODO (`chatMessage`: needsYou → `answer`, review → `requestChanges`, draft/ready → a feedback note and ready; pictures become attachments) and the next attempt starts in that chat at once when it may, the message shown first (when it cannot start, the message stays in the chat as a saved turn answered by a note; a failed save keeps it in the message box); queued messages go the same way when the attempt ends; done/cancelled TODOs and read-only ways (one, all, meeting) stay plain chat | Discussion (`send`, `flushQueue`, `sendToTodo`) | none | todo_work `testTodoChatMessage` |
| Scheduler limits: drafts wait for Start; one answering place stays free; a TODO's own chat; Stop cancels and stops the chat; after a quit running TODOs are ready, interrupted, one attempt counted | main, TodoBoard | "drafts wait for Start", "one of the places stays free", "Stop cancels a running TODO", "restart" | `testTodoScheduler`, `testTodoTime`, `testTodoPause`, `testTodoFailureRecovery` (a fake CLI killed, its retries and the Retry badge, the app quitting mid-run) |
| Mark as done: `markDone` from any state but done (draft, ready, needsYou, review, cancelled at once; running: saved done first, then `TodoChats.stop`, so settle passes it), question/report/stand-ins cleared, clocks closed as on any change; done again changes nothing; the TODO below and those waiting by "after" go on; todo_edit `state: "done"` (alone, the list's lock checked; another chat's running TODO is stopped, the TODO's own chat's answer just ends) | TodoBoard (row ⋯ and right-click, cards), the sidebar's ⋯ (`Discussion.markTodoDone`), todo_edit | "mark done stops a running TODO's chat", "settle does not turn a TODO marked done back" | `testTodoMarkDone`, `testTodoEditTool` (done from any state, lock, own chat) |
| Save format: todos.json pretty with sorted keys, older files read, an unreadable or newer file held and never written over; project-info.json the same | TodoBoard, Todo tools, ProjectInfoView, Solo (rules) | "todos.json keeps its shape", "reads back", "an unreadable todos.json is held" | `testTodoStore` (held unreadable files, older files, failed save), `testProjectInfo` |
| Repository lock, two layers: one writer per Git work tree (`--show-toplevel`; two work trees of one repository are written at once; `isHeld` is per work tree) and per documents folder, across app instances (lock files, refused at once), shared locks above; GitLink's commands that change shared refs (branch, switch, merge, fetch/pull, push, the turn's push, stable) take a short "refs:" lock per common dir while they run (waiting up to 60 s), commits do not; `git_branch`/`git_switch` refuse `sub/` branches; refusals say `busyKorean`/`busyEnglish` ("this folder"), and `isBusy` still knows the older texts | Discussion (every writing answer), TodoChatsApp | "a second writer is refused", "released" | `testProjectWork` (repo locks), `testWorkTreeLocks` (two work trees, refs waits, commits pass, another instance's lock file, sub/), `testDocumentsProject` (one writer per folder), `testTodoScheduler` (folder lock) |
| Sub-room work trees (`SubWork`): made outside the repository (app folder `worktrees/`, a test home in tests) on `sub/<split>/<n>` from a clean main HEAD; merged only when reported, its tree not being written, the SHA after the start and on its branch, main clean; conflicts checked against the current HEAD with `merge-tree --write-tree` and returned without merging; files outside the owned ones only warned; `--no-ff`, only a merge it started is aborted; `resync` leaves conflict markers in the sub-room's tree; removed with its branch only once merged and pushed and clean; no stash/reset/force; `sub/` is never pushed | AIChat (P2: delegate tools, split record) | none | `testSubTrees` |
| Sub-room turns (P2): `isSubRoom` runs list and run no git_pull/git_push/git_publish_stable/git_branch/git_switch; `report` only a clean tree's HEAD after the start; `leftover`/`halfMerged` read what a restart left; `discard` removes an unmerged tree and branch (the user's choice); `project_run` one at a time per repository, the others wait in line ("run:" lock file) | AIChat (`Delegate.swift`, ProjectChat) | none | `testDelegate` |
| Scoped tools: `work_plan`, `task_done`/`task_ask`, Git tools only for the live attempt of the run's own chat; a new attempt or the run's end ends the earlier tool sessions (`revokeTools`); documents projects get `project_run` only | ToolHub (15 providers, order unchanged), ProjectChat | "the live attempt gets its tools", "an earlier attempt, another chat and the global list get none", "a new attempt ends the earlier attempt's tool sessions", "a finished run is gone" | `testProjectWork` (scoped tools), `testProjectHandoff` (old-token revocation), `testTodoScheduler` ("task tools only in the TODO's own chat") |
| Git work: fixed argv, no hooks, explicit commit paths, push only main/feature/fix/codex, in a project chat (plain or TODO) one push by the app when the turn ends well (after the review and its fixes; a failed push is the turn's error, the commits stay local), stable only through the card with the exact SHA, `project_run` only registered commands, approved commands checked unchanged, AutoGuard's environment in full auto | ProjectChat (`runProjectSolo`) | none (needs a repository with a remote: app tests) | `testProjectWork`, `testFullAuto`, `testWorkTiming` |
| The work binding: execute, writable only in the project's root and the chat's folder | ProjectChat | "work binding" | `run_conditions.swift` (ProjectChat's own run in the golden file) |
| Approvals: one list for every place, a decision clears them all, 15 minutes unanswered is no and leaves a note; no app-wide off switch (a closed chat window leaves cards waiting; `cancel(room:)` refuses one chat's) | ProjectChat views, ApprovalAlerts, ExternalMCP, ProjectCreator | none | `testProjectWork` (expired, twice, kept), render_chat |
| Asking the user (AskUser.swift, 2026-12-04): `ask_user` (a yes/no card) and `run_outside_sandbox` (one zsh command as the user after the card, AutoGuard's environment, a linked folder only) for every answering AI, never a consulted or side one; at most 3 cards per answer; a project turn's clock stops while a card waits (55 minutes at most, a plain chat 10); the approval timer (`AutoApproval`, UserDefaults `autoApprovalUntil`, `autoApprovalWait`, `autoApprovalScope`) allows a card made with `autoApprove` (these tools and project_run) after `grace` (the user's wait: at once without a card, 1 or 5 minutes; 5 by default) without the user, never a question that cannot be undone or a user-only command (sudo, security, git push, gh, osascript, mail, launchctl, defaults write, …); scope "all" allows every card (Mac control, outside MCP, Mendeley, files outside the folders, user-only commands; a card ending sooner a second before its end) but the floor `neverAuto` (stable, sudo/security/passwd/dscl also by path or quoted, password apps and Eye's own cards, the Keychain's files by any path, diskutil erase, dd to /dev, rm -rf / or ~); cards it settles are left out of the 3 and 12 per answer; each one is a line of `~/Library/Logs/AI Illuminati/auto-approved.jsonl`; it may stay on until turned off | ToolHub (17th provider), Settings (the Auto-approve card), ProjectChat (countdown), AutoApprovalChip (the chat's title bar) | none | tool_hub `testAskUser` |
| Remembered Claude permissions: one chat's rules live in memory; `project-permissions.json` keeps version 1 project rule arrays and optional approval dates and card labels. A user may revoke individual rules for a chat or project, or clear a project's rules. A project change is written atomically; unreadable files are held. Revocation removes the rule from the next launch's `permissions.allow` for that scope; the running call keeps its launch rules and scoped approvals. | ProjectInfoView, AutoApprovalChip, RunConditionsApp | none | tool_hub `testAskUser` (legacy storage, isolated scopes, launch arguments before and after revocation), render_chat `--projects --permission-rules` with `CHAT_BOARD=info` |
| Long jobs (Jobs.swift, 2026-12-04): `job_start` (run_outside_sandbox's card and rules, then a wrapper in its own session runs the command so it outlives the answer and the app; log in the chat folder's `jobs/<id>.log`, exit status in `<support>/jobs/<id>.exit`, the list in `<support>/jobs.json`), `job_status` (state, exit status, log tail; one chat's jobs only), `job_stop` (SIGTERM to the process group, SIGKILL after 5 s); at most 4 running per chat; a restarted app re-attaches a job by PID and its start time, else reads its status or marks it lost; `job_start` hidden with Outside sandbox or Terminal off (status and stop stay, for jobs already running); the running count is checked again under the lock after the card; a `jobs/` that is a link is neither written nor read; an unreadable `jobs.json` is kept beside it | ToolHub (18th provider), ChatTools (`projectJobEnded` → the turn's `jobNotes`), ApprovalAlerts (notification) | none | tool_hub `testJobs` |
| New projects: card first, folder + first commit + GitHub + push, asking again continues the same plan; folderless and documents kinds; paper kind (PaperProject.swift: the bundled template `Resources/paper` as the first commit, private; an existing folder gets only missing template files, nothing over 50 MB or 500 MB in all outside ignored raw data; a paper repository with origin is linked as it is) | ProjectCreate (menus), ProjectMakerLink | none (needs a fake gh) | `testProjectCreate`, `testDocumentsProject` |
| Paper check after an answer (PaperProject.swift, paper plan ②): in a paper project (PAPER.md + manuscript/), when the answer changed manuscript/, results/, figures/, sources/citations.tsv or data/MANIFEST.tsv (since the turn's HEAD, or uncommitted), the app runs its own `Resources/paper/paper_check.py` (`python3 -I -B`, cwd outside the folder, offline), never the folder's copy; errors go back to the same AI once before the push, and the counts are kept as the turn's `paperCheck` (shown under the answer) | ProjectChat (`runProjectSolo`), ChatWindow, ChatRecords | none | `testPaperProject` |
| Paper stage 2 (PaperProject.swift, AIChat PaperInbox.swift, chat folder PAPER_PLAN.md §10 ⑥–⑧): a paper project's answer gets PAPER.md's Status, Current stage and Next steps with the rules (never a linked PAPER.md, at most 512 KB); Project info shows the stage, next steps, Claims/Figures tables, the app's paper_check and the open [해석] sentences; paper_check `--interpretations` lists open marks in prose (sentence before the mark, abbreviations skipped); one inbox row per paper (Mac panel and phone, shown as an Apply/Reject card) has its first sentence: Approve writes `[해석✓]`, Reject `[해석✗]` (a paper_check error until rewritten), only when the sentence is still there, committed alone when the file had no other change, refused while an answer works in that paper; listed again after an answer that changed the paper, at app start and after a decision | ProjectChat, Inbox, RemoteChats, Discussion (start), App ProjectInfoView | none | `testPaperProject` |
| Project memory (ProjectMemory.swift): one note set per project (`groupKey`) in `projects/<id>/memory.json` under the support folder (a test home in tests); notes are added or replaced, never edited in place (the old one archived and linked both ways), a duplicate active note is not saved again, every change is one line appended to `memory-history.jsonl`, which is the record (the notes are its lines replayed, memory.json a copy; a line cut off by a crash is dropped, a damaged history refuses every save); the user edits, pins, archives, restores and undoes any change or a whole meeting cleanup (`batch`; refused when the note changed since), each one more history line; only the user deletes for good, which blanks the text in both files and keeps a hash `mark` that refuses the same words from an AI or a meeting; a meeting cleanup (ProjectMemoryCleanup.swift) applies only agreed edits with evidence from its material, at most 30, folds committed logs older than 14 days into one line per ISO week (archived after 30 days), one batch, recorded in `memory-cleanups.json`; Enterprise chats can add and replace only when every project chat, meeting and TODO list shares their organization, and protected memory keeps that audience across later project membership changes | AIChat ProjectMemoryLink (tools, instruction), ChatWindow (the saved line), App ProjectMemoryView (Project info) | "project memory" | testProjectMemory, testProjectMemoryUndo |
| Project skills (Skills.swift): one folder + `SKILL.md` (agentskills frontmatter `name`/`description` + markdown body, lowercase-hyphen slug) per skill under `<support>/projects/<id>/skills/` (same `groupKey` as ProjectMemoryStore), with `skills.json` (UUID kept across renames, `enabled`, `createdBy`, `userLocked`, `contentHash`, `isNew`, `updatedAt`, and delete `tombstones`) and `skills-history.jsonl` (one line per add/update/delete/enable/disable/set_all_enabled/undo, crash-tail safe); a skill the user locked (`setLocked`, the Skills window's 🔒 switch; saves keep the lock as it was, a new skill starts unlocked) and external file edits (changed `contentHash`, locked until saved in the app) are `userLocked`, so AI/meeting saves return `.needsApproval` ("Inbox 승인 필요") without touching disk; a `skills.json` from before the switch (no `locksCleared`) has its old save-made locks taken off once on load; `undo` normally reverts the latest active change. Chat receipts target their own history entry and reject newer active changes to the same skill. Undo clears a delete's tombstone. A rename and its Undo move the whole folder; every delete keeps the files next to `SKILL.md`, so its Undo restores the whole skill; Undo of an edit keeps `isNew` off once the skill was seen; damaged index/history refuses writes. A knowledge review saves with `batch` (its meeting id) and `undo(batch:)` undoes all of that meeting's active changes newest first, after `undoBlock(batch:)` finds no later change outside it to the same skills | AIChat (`SkillStore` reuses `SkillDocument`/`SkillDirectory`), SkillLink, KnowledgeReview and the Skills window | "project skills" | testSkillStore, testSkillRead, testSkillSave, testKnowledgeReview |

Public names and why (everything else stays internal: `ProjectError`, `ProjectTools`, the lock tables and files, `RunProgress`,
`RunTimings`, `TodoStore.encoder`/`decoder`/`copyIn`, `TodoData.eligible`/`hasCycle`, `TodoScheduler.begin`/`settle`/
`deliver`/`retryDelay`/`chats`/`standIn()`/`standInBrief`/`standInAnswer`, `TodoStore.standIn`, the tools' schemas and scopes):
- Saved values the board, the chats and the tools show (the save format above): `TodoItem` (its stored fields, `State`,
  `timeLine`), `TodoList`, `TodoData` (`item`, `list`, `ordered`, `blockers`, `satisfied`, `linkChoices` for the board's "must finish first" menus, `stopped`, `workers`, `standInDue` for the card's
  "an AI decides in n min" step, `autoAnswerDue` for its "handed to the AI in n min" step, `parkDue` for its "parked in n min" step,
  `mode(_:)` for a TODO's list mode),
  `RunMode` and `TodoList.mode` (the board's mode menu, saved), `TodoPark` and `TodoItem.parked`/`isParked`/`aiHelped`/`wasParked`
  (saved fields; the card's parked badge and reason, todo_list's "(parked)"), `TodoNote` (`by`: who answered in the user's place),
  `TodoQuestion` (`id`: which asking a stand-in answer belongs to; older files get a new one; `Kind`/`kind`: what the app may settle,
  `delegable` for the card's 알아서 해 button, `blocked` kept in the file for older apps, so `encode(to:)` is written out),
  `TodoItem.delegated` (a stored field: the re-ask guard after a delegation), `TodoReport`, `TodoAttachment`, `WorkStep` (a chat turn keeps the plan), `ProjectInfo`, `ProjectInfoData`,
  `ProjectFolder`, `ProjectLink`. Explicit public inits where Swift's memberwise ones are internal (`ProjectApproval`,
  `TodoReport`, `ProjectFolder`, `ProjectChatSummary`, `TodoTurnEnd`, `TodoPark`).
- `TodoStore` (the board's actions, among them `setList(_:mode:accounts:)` for the mode menu, `setReady` and `move(_:before:)` for a row's draft/ready capsule and drag, `shared`, `snapshot`, `current`, `change`, `update`, `file`, `locked`, `url`): the board,
  the scheduler's users and `Discussion` (`workers(room:)`, delete and disconnect).
- `TodoScheduler` (`init(chats:store:)`, `start`, `startNow`, `wake`, `tick`, `onTick` for app-side idle checks such as `KnowledgeReviewLink.runIfIdle` on periodic 30-minute timer wakes without AIProjects importing AIChat, `recover`, `closeClocks`, `cancel`, `crew`, `lock`,
  `waiting`, `nextCheck`, `editing`, `standingIn` for the card's "another AI is answering" line, `retrying` for a ready row's
  "Retry 1 of 2" badge and its reason (since 2026-11-16), `question`, `instruction`, `threshold`, `maxAttempts`, `standInDelay`, `chatMessage` for a message
  the user writes in a TODO's own chat, `markDone` for [Mark as done] on the board, the sidebar and the cards, which must stop a
  running TODO's chat, `delegate` for the card's 알아서 해) and `TodoChats`, `TodoPhoto`,
  `TodoTurnEnd`, `TodoStandInReply`: how the chat side plugs in (P0; `TodoChats.standIn` has a default that asks nobody and `userWrote` one that says no, for fakes). `TodoScheduler.noCrew` and `init(discussion:store:)` are app extensions.
- `TodoItem.localOK` and the `local:` of `TodoChats.crew`/`TodoScheduler.crew` (2026-12-02, docs/LOCAL_AGENT_PLAN.md stage 6): a
  local-ok TODO (todo_add/todo_edit `local_ok`, saved only when set) may be led by a model on this Mac with hands; the
  chat side picks it (AIRuntime's `LocalHands.enabled`) with the cloud crew's lead as its reviewer, who checks the diff
  and commits (ProjectChat). Without such a model the usual crew does it.
- `TodoItem.pieceName`/`finishPlan` and `TaskLink.doneGate` (2026-12-22, TODO Goal 2/4): a TODO's run keeps AIChat's goal; the
  chat side reads which piece runs and the finish's own plan to make its checklist, and sets the gate that refuses task_done
  while the goal has items todo or doing (AIProjects cannot see the live goal).
- `TodoGoalSnapshot` and `Line` (TODO Goal 3/4): AIChat passes the matching running TODO's checklist through
  `TodoTurnEnd.init(error:unreviewed:goal:)`. The scheduler saves it as `TodoItem.goal` for the board. The initializers
  and fields carry counts (`total`, `done`), `moved` and `lines` (`id`, `text`, `state`, `evidence`, `reason`).
  `open`, `blocked` and `listing` let the board and scheduler show the same remaining work. Tested by `testTodoGoal` and `testTodoScheduler`.
- `ProjectChatSummary`, `ProjectChats.list`: what project code may read of a chat (id, time, project, lock, the open turn);
  `TodoProject` (`all`, its fields): the board's and todo_add's project list.
- `ProjectWork` (`acquire`, `release`, `busy`, `isBusy`, `isHeld`, `busyKorean`/`busyEnglish`, `register`, `finish`, `active`,
  `workBinding`, `revokeTools`), `Notification.Name.projectReleased`/`todoNeedsUser`: the chat's writing answers, ToolHub
  (`revokeTools`, set once when it starts), ApprovalAlerts. `isHeld`, `active`, `busyEnglish`, `projectReleased`, `tick`,
  `recover`, `maxAttempts`, `startDrafts`, `url` and TodoItem's `attempts`/`notes`/`report`/`interrupted` are public also so the
  contract can watch the state changes from outside (nothing else of the module was opened for a test).
- `ProjectRun` (the turn's capability: `init`, `nextAttempt`, `endAttempt`, `validate`, `checkpoint`, `setPlan`, `setAppStep`,
  `note`, `log`, the `on…` callbacks, `generation`, `attempt`, `deadline`, `committed`/`pushed`; `bigWork`: a retried, helped or hour-long split TODO, which the chat runs at a higher thinking level; `deferPush`/`pushWanted`: a project chat (plain or TODO) sets `deferPush`, git_push only asks, and the chat reads `pushWanted` at the turn's end; `reviewPending`: the chat says whether this turn's review was not requested yet, so git_push reminds the AI to call request_review first), `ProjectProcess` (`run`,
  `git`, `inspect`, `documents`, `Reply`), `ProjectCenter`, `ProjectApproval`, `ProjectRules` (`read`, `Part`),
  `ProjectInfoStore`, `ProjectCreator` (`prepare`, `create`, `createFolderless`, `folderlessBinding`, `summary`,
  `defaultLocation`, `Plan`): `runProjectSolo`, the menus, Project info, the review (`ProjectSnapshot`).
- `PaperProject` (`isPaper`, `head`, `touched`, `check`, `fixNote`, `Check` with `errors`, `lines`, `summary`; 2026-12-11): the
  chat's paper check after an answer (ProjectChat) and its line under the answer (ChatWindow); the rest (template copy, counts) stays inside.
  Stage 2 (2026-12-12): `brief` (PAPER.md's status, current stage and next steps for the answer's rules, ProjectChat),
  `status`, `Status`, `Row` and the `Check` counts `tbd`, `interpretations`, `refs`, `unquoted`, `rejected` (the paper state on the
  App's Project info tab), `interpretations`, `Interpretation` and `decide`/`Decision` (the [해석] cards of AIChat's PaperInbox, Mac
  inbox and phone), `hasRejected` (a rejected sentence goes to the next answer's paper_check note, ProjectChat). Parsing PAPER.md, the paper_check runs and the file change stay inside.
- `ProjectApproval.command`/`same` and `ProjectCenter.preapproved` (sub-room P3): a project_run card carries its command line and
  its `CommandIdentity` key (executable's real path, arguments, work tree, `.ai-illuminati.json` bytes, permission, and the bytes of every script in the tree and of the folders of the files it names),
  so the chat can gather a sub-room's card in its main room and let the very same command through for that split; the hook is
  asked before a card is shown.
- `AskLink` (`shared`, `answerToken` set by the chat so a card ends with the room's answer, `Outcome`, `plainWait` which tests shorten), `AutoApproval` (`untilKey`,
  `grace`, `choices`, `until`, `active`, `start`, `stop`, `at` for a card's "auto-approved in n min"; `choiceKey`, `hours`, `left`
  so Settings and the chat's title-bar chip show the same timer in the same words), `ProjectApproval.autoApprove`,
  and (2026-12-26) `waitKey`/`waits`/`setWait`/`waitTitle` (at once, 1 or 5 minutes), `scopeKey`/`Scope`/`setScope`/`scopeTitle`
  (safe cards only or everything), `forever`/`endless`/`shownLeft` ("until turned off", kept across restarts), `summary` (the
  menu bar's line with its Off), `logFile` (auto-approved.jsonl, opened from Settings and the chip) and `ProjectApproval.neverAuto`
  (the floor the app never allows: stable, passwords and the Keychain, wiping disks; set by the App's Mac control card),
  `AutoApproval.scope`, `wait`, `untilSeconds` (2026-12-27): the values that hold (sealed), read by the App's phone 권한 screen and
  the chip and Settings, which show what holds rather than the stored text; the floor now also covers the app's own permission switches
  (`switches`: `defaults write/delete` of them, the whole domain deleted, imported or renamed, the plist named in any command or written by a file tool),
  `ProjectCenter.decision` (which way a card ended, so the tool can tell the AI the timer allowed it, or that nobody answered) and `autoApproved` (the
  settings card's recent list): asking the user from any AI (2026-12-04). `AskLink.native(_:context:readsOnly:)` (2026-12-04):
  Claude's own permission questions as the same card ("Just this once"; its own limit of 12 per answer; opinion mode
  refuses file edits without a card; the "Outside sandbox" switch refuses and closes it, checked again after the card
  before anything is allowed or saved; an answer that ended says so), called by the app's `RunConditions.permission`.
  Codex's questions too (CodexAppServer): its commands (run outside its sandbox as the user) are never auto-approved or
  remembered, and show their folder; its host allow reads "For this answer" (acceptForSession). Files outside the AI's
  folders, read or changed, are never auto-approved; a change shows its diff. With the AI's web off, a remembered host
  is not used and none is remembered.
  Remembered answers (2026-12-04): `native(_:context:readsOnly:project:)` takes the chat's project; `ApprovalScope`
  (`chat`, `project`, `label`) and `ProjectApproval.scopes` are the card's extra Allow buttons ("For this chat", "Always in
  this project", hidden without a project, and with none for user-only or cut commands and files), which every card
  view (chat, approval window, inbox, iPhone through RemoteChats) shows and sends back with `ProjectCenter.decide(_:allow:scope:)`.
  `PermissionRules` (`shared`, `rules(room:project:asker:)`): the saved rules (a chat's in memory, a project's in
  project-permissions.json by project id) that the app gives each Claude call as `WorkspaceInvocation.allowRules`; legacy
  bindings check both the Git common path and worktree root for launch, listing, and revocation. The
  same rule asked again is allowed without a card. `asker`: none while Settings by AI turns that AI's outside sandbox
  off, so a remembered rule never skips the card that refuses. A rule is kept only when it is exactly the shown command
  or the asked host's domain. `entries(room:)` gives the title-bar chip its count and list, and `revoke(_:room:)` removes
  a rule from that chat. `entries(project:)` gives ProjectInfoView each `Entry` (`rule` and the optional `savedAt`, `card`
  recorded with new approvals). Its `revoke(_:project:)` removes one rule across the project's bindings, or clears them
  with nil. Both views observe `objectWillChange` so approvals and revocations refresh open lists. The app builds
  `AskLink.nativeHandler(context:readsOnly:project:allowRules:)` from the same launch rules it passes to Workspace;
  that permission callback keeps the running call's approvals across revocations. Checked in testAskUser.
- `JobLink` (`shared`, `resume()` called by the chat at start to find an earlier run's jobs again) and
  `Notification.Name.projectJobEnded` (room, turn, line, ok: the chat adds the line under the answer that started the job,
  ApprovalAlerts shows it as a notification): long jobs that outlive an answer (2026-12-04). AIChat's `ChatTurn.jobNotes` keeps
  those lines with the chat (shown under the answer). Checked in testJobs.
- `JobLink.running(room:)` gives AIChat the room's active jobs for the title-bar chip and deletion prompt.
  Its read-only `RunningJob` exposes `id` for row identity and actions, `command` for the row label, and `started`
  for elapsed time. `Notification.Name.projectJobStarted` (room) and the existing end notification refresh the chip.
  `JobLink.stop(id:room:)` shares the tool's process-group stop and reports whether the job is gone, so the chip and
  deletion can wait on a worker. Stops for the same job are serialized. If the group survives the stop wait, it stays
  listed and watched until it goes away. `JobLink.recentLog(id:room:)` gives the popover a bounded, checked log read through
  the existing job_status reader. All three calls scope access to the given room. Checked in testJobs.
- `ProjectBinding.groupKey`: one project across its worktrees (`SidebarProjects.key` forwards to it). It is the binding's `id`
  when it has one, else the Git common folder or root as before.
- Project ids (2026-11-19): `ProjectBinding.id`/`newID` (AIWorkspace, stored with the binding in chats and TODO lists, so
  one folder can serve several projects; nil = a project linked before ids, keyed by its folder, nothing moved),
  `ProjectWork.identified` (a chat's binding saved before ids gets its key as its id when chats are read; the key does
  not change, so nothing moves; TODO lists keep theirs as saved and match by key), `SidebarProjects.slot` (the App's TODO board picks one root of one project).
  AIChat's `identify` decides the id when a folder is linked; the lock follows the folder (a locked project's folder makes
  new projects with that lock, different locks refuse). Disconnecting keeps the id. `ProjectMakerLink.addChat` returns nil
  when that refuses.
- Work folders (2026-11-19): `ProjectInfo.workFolders`, `ProjectInfoStore.setWorkFolders` (a project's other work folders,
  saved in project-info.json, the key left out while empty), AIChat's `Discussion.workFolders`/`addWorkFolder`/`removeWorkFolder`/
  `useWorkFolder` (the Project info tab lists, adds and switches; the checks, locks and the move of chats and TODO lists stay in
  AIChat). A switch keeps the project's id, so nothing keyed by it moves.
- Project info text shared by the Mac's tab and the phone page (2026-11-26): `ProjectInfoStore.shownRemote` (a remote
  without its user or password), `ProjectRules.note` (what of a rules file the AIs get) and `preview` (the Mac's "Show"); they
  moved here from `ProjectInfoView` so both show the same words.
- Project folders as one list (2026-11-24): `ProjectFolder.writable` (✏️, a plain folder only; saved only when on, an older
  app reads it as read only), `ProjectInfoStore.setRead` (👁: off moves a folder into `workFolders`, where an older app shows
  it as a work folder and no AI reads it), `setWritable`/`editableFolders` (the store owns the rule: no Git around or inside,
  apart from the work folder, the app's data and the other edited folders), `isGit` (the info tab's badge and lock), and
  `ProjectWork.workBinding(editable:)` (a project run keeps those folders writable, so they are backed up and listed in the
  review). AIChat's `soloBinding` and `runProjectSolo` pass them; sub-rooms get none.
- Project memory (2026-11-19): `ProjectMemoryNote` (its stored fields, `Kind`, `State`, `init`), `ProjectMemoryChange` (a history
  line), `ProjectMemoryStore` (`shared`, `notes`, `history`, `add`, `replace`, `Outcome`, `textLimit`, `revision` for the chat's
  "saved to project memory" line): AIChat's three tools and the instruction read and write notes only through it, so the store
  alone owns the files, the archive rule and the history (the info tab and the meeting cleanup will use the same names).
  `ProjectMemoryStore.accessLock` lets AIChat save and enforce the memory’s Enterprise audience across project membership changes.
  The store owns `memory-lock.json`, which is written before AIChat accepts Enterprise content.
- Project memory 3 (2026-11-19): `ProjectRun.memoryWorkers` lets AIChat enable automatic Git completion logs in open and personal rooms and in Enterprise rooms whose entire project shares their lock; `ProjectMemoryNote.commits` stores full hashes for durable deduplication. `ProjectWork.finish` records new commit-creation entries from HEAD reflog (excluding pull/checkout/reset) as one log without an AI call, including local TODO piece commits. Log identities survive edit/archive/delete; automatic logs are sent for 14 days even when pinned. Tested by `testProjectMemory` through real fixture Git commits and completion, no-commit, repeated completion and reload/delete cases.
- Project memory 4, cleanup saving (2026-11-19): `ProjectMemoryEdit` (`Kind`: merge, fix, shorten, archive, add, verify,
  resolve; `ids`, `keep`, `text`, `noteKind`, `verified`, `evidence`, `agreed`, `init`), `ProjectMemoryCleanupRecord` (`Dropped`,
  counts, `deferred`, `attendees`, `manual`), `ProjectMemoryCleanup` (`apply`, `Outcome`, `records`, `last`, `due` and its limits
  `maxEdits`/`logDays`/`weekDays`/`interval`/`minAnswers`/`fullShare`), `ProjectMemoryStore.budget`, `ProjectMemoryChange.evidence`:
  AIChat's cleanup meeting hands its edit list to `apply` and the info tab reads `records`, so the checks (evidence from the
  material, agreement, deleted marks, the 30 limit), the weekly fold of old work logs and memory-cleanups.json stay in the
  store's module; one cleanup is one history `batch`, undone with `undo(batch:)`. Tested by `testProjectMemoryUndo` (its
  cleanup part).
- AIChat calls `ProjectMemoryCleanup.recordAttempt` before starting a meeting so failed or interrupted calls back off for an
  hour across launches. Successful cleanups have a 24-hour automatic interval. `pending` returns proposals whose text
  still passes the deletion check for the next meeting to review with revalidated evidence.
- Project memory 2 (2026-11-19): `ProjectMemoryNote.State.deleted`, `ProjectMemoryChange` `by`/`batch`/`others`/`undoes`/`marks`/`who`/`notes`,
  `byUser`/`byMeeting`, `ProjectMemoryStore` `edit`, `setPinned`, `archive`, `restore`, `delete`, `undo(_:project:)`,
  `undo(batch:project:)`, `undone`, `mark`, and `add`/`replace`'s `by:`/`batch:`: Project info's memory section (App) shows the notes
  and history and changes them only through the store, so undo, delete and the deleted-text marks stay in one place.
- C0, logic moved down from the chat's `extension Discussion` blocks: `ProjectWork.linking` (a chat links a project: the
  root writable, after the linked folders or first for documents), `ProjectWork.moving` (a chat moved into a project;
  `SidebarProjects.moved` forwards), `ProjectRun.setPlan(todos:generation:)` (the stream's TodoWrite list read here, so the
  chat no longer names `PlanLink`), `TodoStore.lockProject` (a locked project's TODO lists).
- The five providers (`shared`, `ToolProvider`'s members; `GitLink.pushDeferred` for the one push at the end of a project turn, after the review and its fixes; `ProjectMakerLink.cancellation`/`addChat`, `TodoAddLink.store`/
  `names` as before): ToolHub lists them in its order.
- `TodoAddLink.written(room:turn:)`: the TODOs a chat's open answer added or changed with todo_add/todo_edit. AIChat's
  busy answer (`Discussion.answerBusy`) reads it so the busy card does not offer to add that answer again; the TODO board
  is app data, not the work tree, so the project lock does not hold the tools back. Tests: testTodoEditTool, testPeerReview.
- Stable publish screen API: `GitLink.publishStable(_:room:onWaiting:)` is public so the App project screen can publish without an AI turn. It acquires the existing repository lock and reuses the Git tool's exact-SHA approval path; its waiting callback updates the screen. The shared publish path fetches first, preserves publishing the exact local main SHA, rejects divergent stable, and supports the first stable publish. `projects_contract` checks approval, refusal, exact SHA and lock release against a temporary local remote.
- Pull main screen API: `GitLink.pullMain(_:)` is public so the App project screen can pull main when its refresh finds main behind origin/main. It holds the repository lock (no pull in the middle of an AI's work) and keeps `git_pull`'s rules: main checked out, clean tree, `pull --ff-only`, never stash/reset. `projects_contract` checks dirty, other branch, busy lock, fast-forward and diverged cases against a temporary local remote. No graph change.
- TODO split execution (AIChat): `ProjectRun.noPush` skips step reviews and deferred pushes, `isTodoPiece` omits
  delegation for the whole group, `todoWasSplit` ends the original turn before review/push, and `todoReviewBase()`
  returns the stored review base to the finish and records HEAD at the first step for splits without a base. The initializer's `todoSplitFullAuto`
  argument supplies the chat's approval mode to the TODO split decision.
  `ProjectRun.usedSubRooms` is set by `Delegate.swift` when delegate_plan opens sub-rooms, so `task_split` refuses a TODO that already
  uses sub-rooms (a TODO uses one of the two, docs/TODO_SPLIT_PLAN.md 1.5).
- TODO split screens (App, docs/TODO_SPLIT_PLAN.md 1.5 step 4): `TaskLink.splitEnabledKey`, the key Settings ▸ Chat's "Let the AI
  split large TODOs" switch writes (off by default; the module reads it). `TodoData.splitLine` and `TodoSplitLine` (`Piece`):
  a board row's place in its split, the pieces done, a stuck step, and the plan's estimate, reason, finish done-when line and
  files, read-only, so the board never sees the split fields themselves. `TodoStore.unpushedPieceCommits` counts the steps'
  own commits on no remote (git, called off the main thread) for "push 안 된 조각 커밋 n개": each step run's HEAD at its start
  (`todoReviewBase`) to its end, which the chat records with `ProjectRun.todoPieceEnded` before it lets the repository go, so
  another chat's commits between the pieces are not counted.
  `TodoStore.restartable` / `restartStep`: the board's "다시 시작" on a cancelled step of a split that is still open (ready
  again, its finish goes on); `setReady` keeps refusing cancelled TODOs.
- Sub-room P2 (AIChat's `Delegate.swift` uses them): `ProjectRun.isSubRoom` (set by the chat for a sub-room's turn: GitLink then lists and runs no git_pull/git_push/git_publish_stable/git_branch/git_switch),
  `ProjectWork.run(for:)` (another module's tool provider finds the live project turn of a tool call, with the same room/generation/cancel checks as GitLink),
  `SubWork.report` (sub_report: the work tree's HEAD only when everything is committed, and the files changed since the start),
  `SubWork.leftover`/`Leftover` and `SubWork.halfMerged` (the restart check: folder, listed work tree, branch, half-done merges),
  `SubWork.discard` (the user's Discard: work tree and branch go also unmerged, its last SHA returned; the only forced Git step).
  `project_run` waits in line per repository (a "run:" lock file per common dir) so tests in two work trees never run at once.
- Sub-room Git work (SUBROOM_PLAN 3, 5; P2's split record and tools in AIChat call it): `SubWork` (`create`, `remove`, `merge`, `resync`), `SubWork.Tree` (`path`, `branch`, `base`, Codable: the split record saves it) and `SubWork.Merge` (`merged`, `conflicts`, `outside`, `head`: what git_merge_sub tells the main room). Work trees under the app folder's `worktrees/<repo hash>/<split>-<n>` on `sub/<split>/<n>` from a clean main HEAD; every step inside the refs lock and the sub-room's work tree lock; merge checks with `merge-tree --write-tree` against the current HEAD, `--no-ff`, aborts only a merge it started; removed only when merged and pushed. Test: `testSubTrees`.
- Project skills & shared SKILL.md format (2026-11-28, `Skills.swift`): `SkillDocument` (`name`, `description`, `body`, `maxSlugLength`, `maxDescriptionLength`, `maxBodyBytes`, `isValidSlug`, `parse`, `render`, `hash`, `read`, `write`), `SkillAuthor`, `SkillRecord`, `SkillTombstone`, `SkillSummary`, `SkillDetail`, `SkillAction`, `SkillSnapshot`, `SkillHistoryItem`, `SkillHistoryEntry`, `SkillOutcome`, `SkillDirectory` (`root`, `list`, `read`, `tombstones`, `history`, `save`, `setEnabled`, `setAllEnabled`, `markSeen`, `delete`, `undo`), and `ProjectSkillStore` (`shared`, `revision`, `folder(_:)`, and the same store API per project `groupKey`). `SkillHistoryEntry.batch`, `save(batch:)`, `undoBlock(batch:)` and `undo(batch:)` (2026-11-28, also on `ProjectSkillStore`) let a knowledge review meeting (AIChat) mark its changes and the Skills window undo one review as a whole, checking every store before undoing any. `save(approved:)` (2026-11-28, also on `ProjectSkillStore` and AIChat's `SkillStore`, 회의 3/3) lets a meeting save a 🔒 skill only when `approved` is the content hash the user approved the change against in the Inbox; the skill stays `userLocked`, and a skill changed since still returns `.needsApproval`. `markSeen` (2026-11-28) clears `isNew` when the user opens a skill in Settings > Manage skills; it writes `skills.json` only, no history line, so it is not undoable and never blocks Undo. `setLocked(_:_:)` (2026-11-28, also on `ProjectSkillStore` and AIChat's `SkillStore`) is the Skills window's 🔒 switch, the only way a skill's lock changes (the user wanted the AIs to keep skills up by themselves and lock only what they choose): like `markSeen` it writes `skills.json` only, an Undo of a content change leaves the lock as it is, and a file edited or put in outside the app cannot be unlocked before it is saved in the app. `SkillRecord.trial`, `isTrial`, `init(…trial:)`, `encode(to:)` and `SkillDirectory.promoteTrials`/`ProjectSkillStore.promoteTrials(_:project:actor:now:batch:)` (2026-12-06, memory plan 5-1/5-2): an AI's or a meeting's new skill is a trial (`skills.json` writes the key only when true, so older files read as regular and older apps ignore it), the [Skills] list and the Skills window mark it (a locked skill never: `isTrial`), and the knowledge review (AIChat) promotes the ones read in two different chats with one update line each in its batch, so its Undo takes them back and a promotion undone is not made again. `SkillDirectory.setTrial(_:_:by:actor:now:)` (2026-12-06, memory review S2): knowledge sync (AIChat) sets the trial mark another Mac's line carries (a promotion or its Undo) as one update line with the text unchanged; a 🔒 or outside-edited skill returns `.needsApproval` and stays as it is, and an update back to trial counts as an undone promotion for `promoteTrials`. Public because AIChat's `SkillStore` writes through `SkillDirectory`. `SkillRecord.trialLockedAt` lets AIChat sync the time a user lock ended a trial, including after the user unlocks it. `SkillReview` (`trialDays`, `regularDays`, `due(_:usage:history:now:)`) and `setEnabled(…batch:)` (2026-12-06, memory plan 5-3, also on `ProjectSkillStore` and AIChat's `SkillStore`): the one rule for "up for review" (an on, unlocked skill neither read nor changed for 30 days as a trial or 60 as a regular one, never counted from before the usage log began), public so AIChat's knowledge review and the App's Skills window ("검토 대상" badge) agree; `batch` lets the review turn an unused skill off inside its batch, so the review's Undo turns it back on. `SkillRecord.enabledAt`, `init(…enabledAt:)` and `SkillReview.unused(_:usage:history:now:)` (2026-12-06, memory review S3/S4): a skill turned back on (the user, or an Undo of the review that turned it off) counts its unused days from then (written only when set, so older files and apps are unaffected), and `unused` also gives the day those days count from, so the knowledge review shows a skill a meeting already kept only after every unseen one, 8 a meeting. Tested by `testKnowledgeReview`. `SkillTombstone.changeAt` and `SkillHistoryEntry.changeAt` (2026-11-28, 연동 A②) give a delete's and a delete's Undo exact time (the ISO dates in the files keep whole seconds; older entries fall back to them), so knowledge sync (AIChat) orders a delete, its Undo and a later delete in the same second. Placed in `AIProjects` so `AIChat`'s global `SkillStore` imports and shares the exact `SKILL.md` parser, locking, history, undo and tombstone engine without introducing a "Common" module; `SkillIndexData` and `SkillDirectory`'s file/helper internals stay internal (boundary checks `SkillDirectory.indexFileName`). Tested by `projects_contract` and `testSkillStore`.
- Usage records (2026-12-05, memory plan 1, `Usage.swift`): `UsageLog` (`shared`, `record(_:chat:in:now:)`, `entries(_:)`, `flush()`) and `UsageEntry` (`count`, `lastUsed`, `recentChats`, at most 3 chat ids), and `ProjectMemoryStore.recordUse(_:project:chat:now:)` / `usage(_:)` for `<support>/projects/<id>/usage.json` (project notes found by a `project_memory_search` with words, project skills read with `skill_read`). Only those two signals count; being in an instruction does not. A usage.json sits next to its store and apart from its history and `contentHash`, so a read never adds a history line; ids only (Enterprise notes and facts too), never synced to iCloud. Uses are saved together once a minute (the app calls `flush()` when it quits); a file there that cannot be read (no permission, damaged, an impossible count) is never written over: it is copied to `usage.unreadable-<time>.json` (like accounts.json, owner only, never over an earlier copy) and started again, or, when even the copy fails, left as it is with the uses kept in memory; a store folder deleted meanwhile is not made again. Public because AIChat's `SkillStore` and `MemoryStore` keep their own usage.json with the same log and the screens and cleanup meetings will read it; placed here like `SkillDirectory` so there is no "Common" module. Tested by `testSkillRead`, `testProjectMemory` and `testMemory`. `UsageEntry.tag(_:)` (2026-12-05, memory plan 1 step 2: "(used n×, last YYYY-MM-DD)" or "(never used)" at the end of the review and cleanup meetings' skill, fact and note lines) and `UsageEntry.line(_:now:)` (the Skills window's, Settings ▸ memory's and Project memory's "마지막 사용 n일 전 · n번" / "아직 안 쓰임" line) are public so AIChat's meetings and the App's screens word a use the same way; tested by `testKnowledgeReview` and `testProjectMemoryCleanup`.
- Evidence check (2026-12-06, memory plan 4-1, `ProjectMemoryEvidence.swift`): `ProjectMemoryEvidence.check(_:roots:token:)` returns the active notes whose cited commit no repository ref reaches any more (a rebase, a force push; one `git name-rev` for every note not checked at this HEAD, cached by note id and HEAD) or whose repository path (under a top folder of a root, like `app/…`, `tools/…`) is gone from the work tree, as `Missing` (`commits`, `paths`, `isEmpty`, `tag` "(evidence missing: commit … / path …)"). It changes no note (a rename is the usual cause). Public because AIChat's cleanup meeting ends each such note line with the `tag` (and its brief and result prompt say to fix the note from new evidence or leave it; removing it still needs evidence like any change) and the App's Project memory screen shows an orange "근거 확인 필요" on the note; it sits here with the store and the Git process. Tested by `testProjectMemoryCleanup` (a fake repository: a commit dropped by a reset and a moved file).
- Stale progress (2026-12-06, memory plan 4-2, `ProjectMemoryEvidence.swift`): `ProjectMemoryEvidence.stale(_:changed:roots:now:token:)` and `staleDays` (14) return the active progress notes unchanged that long (createdAt, or the user's last edit, restore or Undo in `changed`, from AIChat's `ProjectMemoryCleanupLink.touched`) with no commit since on what they name: a cited commit, a changed file they name with its extension (a path, or a bare file name; no part of a name, no folder), or a subject sharing two rare words with them (ASCII words of 4+ letters and Korean words of 2+ syllables, minus each root's everyday words: in 20+ or the top tenth of its last 200 subjects). One `git log -n 200` and one `git log --name-only` per root; no roots: the age alone; a root Git cannot read is left out, none readable marks nothing. Commit citations skip UUIDs, #colors, 0x numbers and hex words without a digit (also in `check`). It changes no note. Public because AIChat's cleanup meeting ends each such line with "(stale progress: 14+ days)" and tells the meeting finished work becomes a log note (a `fix` with `noteKind` log), stopped or unclear work stays; it sits with the evidence check and the Git process. Tested by `testProjectMemoryCleanup` and `testProjectMemoryStale`.
- Same work (2026-12-06, memory review P2, `ProjectMemoryEvidence.swift`): `ProjectMemoryEvidence.SameWork` (`init(_:)` from a project's notes, `matches(_:_:)`) says whether a text and a note name the same work: a commit both cite ([brackets] or the note's `commits`, the same rules as `check`), or two rare words shared (`stale`'s words, minus the everyday words of the project's own notes). Public because AIChat's knowledge review pairs a work log note with an open fact as a "possible conflict" only then (a log note is always finished work, so most of them disagreed with any "~중" fact); it sits with the word and commit rules it shares with `stale`. Tested by `testKnowledgeReview`.
- Held kind changes (2026-12-06, memory review P3, `ProjectMemoryCleanup.swift`): a cleanup's agreed merge or fix that would change a note's kind other than progress → log is not saved; it is kept in the record as `ProjectMemoryCleanupRecord.held` (`ProjectMemoryKindChange`: `project`, `meeting`, `at`, `merge`, `before`, `note`, `evidence`, `decidedAt`, `applied`, `id`), listed by `ProjectMemoryCleanup.waitingKinds()` and decided by `decideKind(_:project:apply:now:)` (`KindDecision`: applied, rejected, changed, failed). Apply saves it under the cleanup's batch (one more history line of the usual form, so the cleanup's Undo takes it back) only while every note is as the meeting saw it and the cleanup is not undone; otherwise it closes as changed. Public because AIChat's Inbox (Mac panel and the iPhone page) shows each one with a diff and Apply / Reject, as for the knowledge review's changes. Tested by `testProjectMemoryCleanup`.

### AIChat (`app/modules/AIChat/`: ChatRecords, SyncSnapshot; ChatValues went to AIChatRecords in T4), step C1a
A chat's record and where it is kept: `Conversation` (chats/<id>.json), `ChatTurn` and `ChatTurn.Entry`, `ChatConfiguration`,
`ChatStore` (`dir`, `loadAll`, `save`, `delete`, `links`), a synced copy's `SyncSnapshot` (it holds turns; `SyncSnapshot.swift`) and the
record's helpers (`ChatTurn.Entry.reply`/`shortLine`, `ChatTime`, `SpeechLength`). `ChatTurn.finalModel` and
`ChatTurn.Entry.model` (optional, so older chats open as they were): the model a reply ran on when its output named it,
kept apart from `finalBy`/`speaker`, which colors and speaker matching read. Moved as they were: the declarations are
the same lines with `public` and an explicit init; the old files lost them (Discussion.swift, Attachments, RoomDocuments,
MaterialReader, Collaboration, Vote, Route, Meeting, DeviceSync). Depends on `AIAccounts`, `AILocalization`, `AIRuntime`
(`ReplyHeadline`), `AIWorkspace` (`WorkspaceBinding`, `WorkspaceChange`), `AISpaces` (`SpaceDraftNote`, `SpaceSyncNote`) and
`AIProjects` (`WorkStep`). The direction is Chat → Projects: Projects keeps deciding commits and TODO state changes and
names no chat type; Chat calls its public functions.

| Promise | Users | Module test (`chat_contract.swift`) | User tests |
|---|---|---|---|
| Older chats are read as they were (old keys `keepSessions`, `school`, `maxTurns`, `peerReview`/`peerAccountID`, turns without `mode` or times) and saved again with the same content as before the module: the fixtures' `*.saved.json` were written by the app's own ChatStore at f05fd72 (compared as JSON: JSONEncoder's key order differs run to run, before and after alike) | Discussion, DeviceSync, ChatSearch, ChatTools, Memory, ChatStorage, every test | "old keys are read", "… saved as before" (three fixtures in `tools/tests/chat_fixtures`: the oldest discussion, a locked synced project chat with most fields, a meeting's chat) | mode2 "legacy decoding", testDeviceSync, testChatSearch |
| Newest first; an unreadable file skipped; a blank chat not written; files 0600 | Discussion | "all readable chats, newest first", "a blank chat is not kept", "a chat file is 0600" | mode2 (persistence), testAutoMeeting (order, indirectly) |
| Delete: the links' purges in order, `<id>.work`, documents, `<id>.assets`, `<id>.json`, then `deleted`; the first failure throws and keeps it and what follows | Discussion (`removeChats`), Meeting | "a failure stops at once", "a failure keeps every place after it", "sessions, backups, then the documents' folder, deleted last" | `testChatLinks`, mode2 storage |
| Pictures at <id>.assets/<picture id>.png, a bad picture refused (since T4 `ImageStore` is in AIChatRecords; this contract still checks it through ChatStore) | Attachments, Pictures, TodoChatsApp | "a picture lives in the chat's .assets folder", "a bad picture is refused" | mode2 attachments ("deleting chat must remove copied images") |

Since 2026-11-13: `Conversation.queued` (`[QueuedMessage]`, messages sent while it answered, as typed) and
`ChatTurn.followUps` (messages its answer read while it ran) are optional fields, so older chats read as before and
are saved without them; `QueuedMessage` (`id`, `text`, `images`, `mentions`, `route` as a `RouteChoice` raw value, `sentAt`,
one public init) is a saved value too.

Since 2026-11-15: `ChatTurn.digest`/`digestBy`/`digestAccountID`/`digestModel` (opinion mode: one AI's summary of the
answers, Route.swift, digestOpinions) and `answersOpen` (its answers unfolded) are optional fields, so older chats read as before and a
synced copy shows the summary and the fold; `final`/`moreAnswers` keep the answers themselves.
Since 2026-12-22: `ChatTurn.digestStances` (optional): each answerer's stance in 1 to 3 words, read from the summary's closing
`[stances]` block (Route.swift, splitStances; the block itself is cut from `digest`) and keyed by `answerNames`, for the answer chips;
public like the other saved turn fields, so a synced copy carries it. nil: no block, a broken one, or an older turn.
Since 2026-12-22: `ChatTurn.goalNote` (optional): a Goal turn's one line of what it did to the chat goal ("#1 완료 · #2 진행 중",
"변화 없음" when nothing moved), written by the app on every goal change in the turn (ProjectChat, `ChatGoal.turnNote`); the chat
folds the turn's Steps card under it (ChatWindow `GoalTurnLine`). Public like the other saved turn fields. nil: no goal that turn, or an older turn.

Since 2026-11-16: `ChatTurn.cutOff` (optional): `final` is a reply cut off before its end (the CLI was killed, failed or
timed out, the usage ran out with nobody left, the app quit). The chat says so with Try again, and the next answer's context
marks it unfinished so it continues from there (Solo.swift `keepCutOff`, Discussion `recoverInterrupted`).

`ChatStore.lastLocalModels` (2026-12-03): the app start's move to Illuminati keeps each chat's last local model as its model.

Public names and why: the record types' stored fields and their inits are the save format (every reader and writer of a
chat uses them; Swift's memberwise inits are internal, so each type got one public init with the same order and defaults);
`ChatStore` and `Links` (C0's seam, set by `ChatLinksApp.connect`); `SyncSnapshot.version` (DeviceSync reads copies; `ImageStore`,
`RemoteChat.Status` and the other values moved to AIChatRecords in T4 with these reasons); `ChatTime.stamp`/`day`/`when`,
`SpeechLength` (the chat window and the discussion modes); `Entry.reply`/`shortLine`. Internal: `ChatTime.calendar` (the
boundary check), `ChatTime.format`.

C1a falsification table: `docs/modules-history.md`.

### AIChat, step C1b: Discussion and everything it runs (2026-11-12)
Moved whole (`git mv`, bodies unchanged except the lines below) from `app/macos` into `app/modules/AIChat`: Discussion, Solo
(plain chat, `AutoPick`), Route (the way a message is answered, `RouteSorter`), Meeting (meetings, `ConveneLink`), Debate,
Collaboration, Vote, Peer (ask_ai, the review, `PeerLink`), Attachments, RoomDocuments, MaterialReader, ChatTools (`ChatLink`),
Memory (`MemoryStore`, `MemoryLink`), ChatStorage (`StorageLink`), CollabLog, Pictures, Enterprise, ChatSearch, ChatFind,
ChatNotes, TodoChatsApp (Discussion as Projects' `TodoChats`), ProjectChat, ProjectCreate, SidebarProjects, DeviceSync (chats
from other Macs: a chat's synced copy), and the chat window's own views: ChatWindow, Markdown, SpaceView, WindowDrag; new
ChatUI.swift (`PlainHitButtonStyle`/`.plainHit` and `SidebarHeader` out of Settings.swift, the TODO state's `title`/`color`
out of TodoBoard.swift) and ChatApp.swift (what the chat gets from the app). Every `extension Discussion` is now inside the
module (stage 1: none in `app/macos`), so Discussion's state stays internal.

Why the chat window went with it: with the views in the app, the app would need about 117 of Discussion's members public
(measured), which the roadmap rules out; ChatGPT (school) and Gemini, asked, said the same and advised against hiding them
behind `@_spi`. In the module the views use the state directly, and the app reaches the chat through the names below.

Direction: AIChat → AIProjects (and Workspace, Runtime, Spaces, Accounts, Localization). Projects names no chat type.
What the chat gets from the app, set by the app (the chat side names none of these app parts; unset it runs plainly):
- `ChatSettings` (protocol, `AppModel` conforms: `extension AppModel: ChatSettings {}`): the 15 settings the chat reads
  (accounts, usage, chat rules, local model, picture makers, team picks, collaboration, opinion digest, shared folders); `Discussion(model:)`
  takes it, `ChatView` is generic over it so the window still observes the settings.
- `ChatApp.run` = `RunConditions.app` (RunConditionsApp.swift): set in `ChatLinksApp.connect()` (main.swift and mode2, as in C0).
- `ChatApp.screens`: the TODO board (row, board, a chat's cards), Project info and its rename, the icon, `openSettings`
  (2026-11-26: the sidebar's bottom Settings button, set in main.swift, which owns the window; it replaced `manageItems`, the
  items of the old Manage chats menu, whose Connect iPhone and Delete all chats moved to Settings → Chat with
  `Discussion.deleteAll`/`canDeleteAll`, now public for that card), `approvals`
  (2026-11-23: the inbox opens the app's approval window for an outside tool's request; set in main.swift with ApprovalAlerts),
  `inboxCard` (2026-11-23: a TODO's answer or result box in the inbox panel, the board's own TodoCard in its narrow form, so the
  panel calls what the board and the chat card call and shares their draft), `todoPanel` (2026-11-24: a project's TODOs on the
  right of its Project info, in the inbox's place; the app's ProjectTodoPanel beside the board it shortens):
  set in the new `ChatScreensApp.connect()` (main.swift after ChatLinksApp, stage 1 checks the place; the chat preview too).
- `FolderSources` / `FolderSource`: outside folder kinds shown in the sidebar's Shared folders after the local ones (their
  + menu item, rows and folder count); none is registered since Google Drive was removed (2026-11-25). Only the list is joined,
  each kind keeps its own storage; a cloud drive is one entry.
- `toolFailure` is the module's copy of `ToolHub.failure` (the same reply shape); `RunConditions.app` inside the module forwards
  to `ChatApp.run`, so the chat's calls read as before.

Stays in the app (what the user sees of other parts): Settings (all tabs, Memory/Rules/Storage windows), TodoBoard, ProjectInfoView,
GitBranches, ExternalMCP/RemoteMCP, ToolHub (the providers in their order, stage 1
checks the list), ApprovalAlerts, MenuCards, main, Login, Updater, Icon, LocalModels, RunConditionsApp, ChatLinksApp,
ChatScreensApp. Two app edits besides imports: `StorageListView.measured` (one string the compiler could no longer type-check
inline once the names came from another module; same text) and the `AppModel` conformance line.

Public names and why (found by the compiler, not by hand: a script opened only what an app file or a public protocol asked for;
everything else, Discussion's state above all, stays internal):
- Discussion (about 30 of its members): `init(model:)`; what main.swift does with the chat (`open`, `current`, `anyRunning`,
  `cancelAll`, `discardPendingImages`, `draftsFile`/`saveDrafts` (2026-11-15: main.swift says where each chat's unsent message
  box is kept, the app's own `drafts.json`; tests leave it nil and keep boxes in memory; quitting writes them), `unreadFile` (main.swift says where Unread is kept, the app's own `unread.json`, this Mac only; tests leave it nil), `importingMaterials`, `fillSpaceLocks`, `runningRooms`/`stoppingRooms` and their
  publishers); what the app's screens show (TODO board: `conversations`, `conversation`, `currentID`, `label`, `openBoard`,
  `viewingBoard`, `boardProject`, `hover`/`hoverKey`, `model`, `finishedTodoChatCounts(project:)` (eligible counts for the cleanup menu)
  and `deleteFinishedTodoChats(project:olderThan:)` (project-scoped cleanup after confirmation);
  `stoppingJobsForDeletion` and its publisher let Settings show progress and the TODO board disable repeat deletion
  while the chat waits for jobs to stop. Project info: `listedConversations`, `showBoardTab`, `showTodoPanel` (2026-11-24: the
  TODO panel's ✕ and Project info's "TODOs left" open or close it and keep that choice),
  `disconnectProjectFolder`, `openTurn` (2026-11-19: a project memory note opens the chat and message it was written in); approvals: `approvalChatName`, `viewingRemote`, `approvalHome` (sub-room P3: a sub-room's request is answered and
  noticed in its main room, ApprovalAlerts); `markTodoDone`: the board's and cards' [Mark as done],
  the same confirmation as the sidebar's ⋯); `TodoChats` (P0's seam, all its members);
  `Discussion.meets`/`autoPicked` (Settings' team picks); `reloadPictures(_:turn:done:)` (2026-12-01: the phone page's
  "Load picture again" under an answer's missing pictures, PhoneAccess; the Mac's card calls it inside the module).
- ToolHub lists AIChat’s nine providers (`shared`, `active`, `tools`, `call`; `MemoryLink.newestTurn` binds session tools to a turn). `SkillLink` exposes `skill_read` to active member and side answers. `SkillLink.assistantSkills()`, `assistantRead(_:)` and `assistantPropose(_:evidence:turn:question:outside:)` (2026-12-06, memory plan 3-5, 3-6; `outside` from assistant memory 3/4: a candidate from a turn that read outside writing is marked `tainted` and goes straight to the Inbox, never a review meeting) are what the App hands the assistant, which has no chat for SkillLink's own gate: global skills only (a project may be an Enterprise one), and a memory candidate from source `assistant` under the same switches as `memory_propose`, one per turn and three a day; tested by `testKnowledgeCandidates`. The app also calls it for Ollama through `RunConditions.readSkill`, which lets AIRuntime replay a read-only skill request without a CLI. `RunConditions.editSkill` lets the app route an Ollama skill write through the same live-turn gate.
  `DelegateLink.enabledKey`/`enabled`: Settings ▸ Chat's "Split into sub-rooms" switch (off by default) writes the key the module reads.
- `Conversation.goal`, `ChatGoal` (fields, `Item` and its `State`, inits, `open`/`blocked`/`doneCount`/`active`/`live`, `settle`, `fingerprint`,
  `counts`, `listing`, `resumeMark`) and `GoalLink` (2026-12-21, 끝까지 일하기): the goal is part of the chat's saved record, so its type is
  public like the record's other values; `GoalLink` is the ninth provider ToolHub lists. `ChatTurn.stoppedBy` is a saved field (who stopped a run).
  `ChatGoal.Item.started`/`ended` (2026-12-22, Goal card 1/3): saved fields the app sets on each state change, for the goal card's times.
  `ChatGoal.todoKey` and `ChatGoal.Item.origin` (2026-12-22, TODO Goal 1/4): saved fields saying which TODO made a goal and whether
  an item came from the TODO's detail, a change request or the AI, so the TODO run and the board can tell them apart.
- `Conversation.subOf` and `SubRoomLink` (`room`, `split`, `n`, one public init): a sub-room's chat record says which split it works
  for, so it is saved with the chat like `meetingOf` (the chat window and synced copies read the record type).
- `Conversation.agentOf` and `AgentRoomLink` (`room`, `turn`, `toolUseID`, `description`, `type`, `running`, `failed`,
  `lastTool`, `endedAt`, one public init): a Claude subagent's read-only record (AgentRooms.swift) is saved with the chat like
  `meetingOf`, so the record type stays in the saved chat.
- Settings' tabs: `MemoryStore`/`MemoryItem`/`MemoryData` (`MemoryItem.lock`, 2026-12-05: a fact saved in an Enterprise chat keeps that
  chat's lock, so the memory window marks it; `MemoryScope` (`core`, `work`, `personal`, `title`), `MemoryItem.scope` and `MemoryStore.setScope(_:_:)`,
  2026-12-05 (memory plan 2-1): optional relevance category shown and edited in Settings ▸ Memory's `MemoryRow`, where user choices take priority over
  AI/review suggestions; `MemoryStore.assistantRule(question:)` gives the assistant the open facts that match its turn,
  tested by `testMemory`; `MemoryStore.recordUse(_:chat:now:)` / `usage()`, 2026-12-05: facts `memory_search` found, in
  `<support>/memory/usage.json` through AIProjects' `UsageLog`, for the memory window and the review meeting, tested by `testMemory`;
  `MemoryStore.keptCopy`, 2026-12-06: the newest `memory.unreadable-<time>.json`, a memory.json that could not be read, copied aside
  (like accounts.json) before the first save over it, for the memory window's line and its Finder button, and
  `MemoryStore.fileUnreadable` (memory.json there but unread, nothing saved over it yet: the window says so first) and
  `MemoryStore.enterpriseUnreadable` (2026-12-06: enterprise.json there but unread, left untouched while locked saves fail, so Settings ▸ Memory says so), tested by `testMemory`), `SkillStore` (2026-11-28, `Skills.swift`: global skills under `<support>/skills/<name>/SKILL.md`, wrapping `AIProjects.SkillDirectory` with `shared`, `folder`, `revision`, `list`, `read`, `tombstones`, `history`, `save`, `setEnabled`, `setAllEnabled`, `markSeen`, `setLocked` (the Skills window's 🔒 switch), `delete`, `undo`, and `save(batch:)`, `undoBlock(batch:)`, `undo(batch:)` for a review meeting, `save(approved:)` for a change the user approved in the Inbox, and `recordRead(_:chat:now:)` / `usage()` (2026-12-05, memory plan 1: `skill_read` uses in `<support>/skills/usage.json` through AIProjects' `UsageLog`, for the Skills window and the review meeting; tested by `testSkillRead`); tested by `chat_contract` and `testSkillStore`), the knowledge review (2026-11-28, `KnowledgeReview.swift`: `KnowledgeReviewLink.run(in:done:)` for the Skills window's [Review now] (`done` gets its end line), `KnowledgeReviewLink.runIfIdle(in:now:done:)` for automatic idle scheduling from `TodoScheduler.onTick` and the app's idle timer (`ChatLinksApp.reviewKnowledge`), `KnowledgeReviewLink.isReviewHost` hook for iCloud sync's designated review Mac (default `{ true }`), `KnowledgeReview.records()`/`undo(_:)`/`Outcome` and the recorded values `KnowledgeReviewRecord` (`Result`, `Outcome`, `applied`, `waiting`, `partial`, `promotedCount` (2026-12-06, memory plan 5-2: trial skills the review made regular, for the window's last-review line and its Undo button), `encode(to:)` for backward-compatible reading of older records) and `KnowledgeDecision` (`Action`, including `classify` for batch scope classification of unclassified open facts, and `merge`/`disable` (2026-12-06, memory plan 5-3) for skills up for review: merge into a similar skill, then turn off; turn off; Undo with the review, never deleted), which the window reads to show the last review, mark partial reviews and undo it; tested by `testKnowledgeReview`), `ChatStorage` (`report`, `items`, `format`, `Report`, `Room`, `Kind`; AIChatRecords since T4),
  `CollabMode`/`CollabLog` (AIChatRecords since T4), `RouteJudging` (`rulesOnlyKey`, `status`: Settings → Chat's Message sorting picks AI or rules only and shows who judges now; the local `RouteSorter` was removed 2026-12-22), `BusyChoice` (fields, `State`, `init`: `ChatTurn.busyChoice`, the card under a plan answered while another job held the project, kept with the turn like `SpaceDraftNote`), `ApprovalAlertSettings`, `AIColors` (each AI's color: the color window changes what `Account.Provider.color` draws; `revisionKey` lets their views redraw), `AIColorWindow` (`show`, `menuTitle`: Appearance's "Change…" and the usage menu's "Change <AI> Color…" open the same window as a right-click on an AI's name in the chat), `DeviceSync` (settings, start, scan, the notes the links call; `deviceID` and `deviceName`: the Usage window puts this Mac's token ledger in the same folder under the same id and name, so a Mac is one Mac in both; `offerConnection`, `onlineHosts`, `checkOnline`, `RemoteConnection` (`init`) and the settings' `shareConnection`/`sharesConnection`: the app's phone page (PhoneAccess.swift) hands over its address and Tailscale's online Macs, which the module cannot read, for Other Macs → connect in MacConnect.swift; the settings' `syncKnowledge`/`syncsKnowledge`: Settings' Skills & Memory switch for KnowledgeSync, kept with the sync folder it writes to),
  `ChatLink.conversations`; the board and Project info: `SidebarProjects` (`key`, `group`, `pickerName`), `ProjectGroup`,
  `SidebarFold` (`projectPage` and `projectPageRange` let Appearance read, save and bound the regular project chat count shared by the Mac sidebar and iPhone page), `BoardTab`, `PictureDrop`, `Enterprise.permits`, `Enterprise.closedReads` (2026-12-06: RunConditions.app gives each answer the locked facts' file and the records of the Enterprise chats that AI may not see, as `WorkspaceInvocation.closedReads`), `ProjectLockSection` (Project info's lock setting; the lock stays the chat's), `AutoPick.fiveHour`/`weekly`, `TodoItem.State.title`/`color`;
  main: `ChatWindow`, `SpaceRefiner.watchLibrary`,
  `ApprovalListView`, `Blocked.count(requests:todos:)` (ApprovalAlerts uses it for the Dock badge, which counts pending approvals and TODO decisions like the chat's banner); everyone's views: `PlainHitButtonStyle`/`.plainHit`, `SidebarHeader`.
- `LocalMemoryBar` (2026-12-01, `LocalChip.swift`: `init(memory:height:)`, `modelColor`/`othersColor`/`freeColor`,
  `color(_:)`, `pressureTitle(_:)`): the usage panel's local model block (App, LocalHUD.swift) draws the same bar, colors
  and pressure words as the chat chip's popover, so the two never disagree. Since B6 (2026-12-25) it takes ModelHub's
  `LocalLoad.Memory` and `LocalLoad.Pressure` (AIModels), not LocalGauge's, so the chip names no LocalGauge; LocalHUD converts.
- `MarkdownText` (`init(text:size:)`, `body`) and `CopyButton` (`init(text:key:)`, `body`), 2026-12-08: the assistant's lane
  (App, AssistantApp.swift) draws its replies with the chat's Markdown blocks (tables, lists, headings, code cards) and the
  same copy button, so the two screens read alike; the parser and `CopyFeedback` stay internal.
- `ChatSettings`, `ChatApp` (and `Screens`), `FolderSources`/`FolderSource`: the seams above.
- `ProjectMemoryCleanupLink.runIfIdle(in:project:manual:)` lets the app's timer and Project info start a cleanup on the
  main thread. It returns whether a hidden meeting started. Manual requests bypass the automatic due condition and
  still require an idle app and two available accounts. The cleanup date marks the start of the evidence window for
  the next meeting, so work completed during a cleanup can be considered next time.

| Promise | Users | Test |
|---|---|---|
| Regular project chats start at three. Appearance saves a count from one to twenty on this Mac. Changing it resets the Mac's regular project chat expansions. The iPhone page uses the same count for its base and increment, even when it requests fewer rows from an earlier expansion. | Appearance, ChatWindow, RemoteChats | testSidebarProjects, testPhoneServer |
| Idle finished TODO chats appear in Mac sidebar search and while their local chat, meeting or sub-room is open. The project TODO board opens their saved chats and offers confirmed cleanup with the 30-day or all cutoff, keeping pinned chats, protected chats, ongoing work and TODO records. Chat tools still search and read saved chats under the existing access rules. | ChatWindow, TodoBoard, ChatLink | testSidebarProjects, testFinishedTodoCleanup, testChatTools, screens |
| ask_ai from an answering CLI reaches another kind of AI through the app's tool socket (ToolHub → PeerLink → Peer → Answerer), read only and unable to ask on; the reply goes back into the answer and shows as a card | ToolHub, the CLIs | `chat_cli.swift` `testChatThroughCLI` (fake claude/codex CLI, no answer hooks), testAskAI (whom: "a different kind first, even when…" added in C1) |
| A meeting runs in its hidden chat with both members' CLIs and brings the result back as the answer | ChatWindow | `testChatThroughCLI`, testPickedRoute, testMeetingTool |
| The idle app can start a hidden project memory cleanup meeting using the default team. It sends active notes, updated chat summaries, recent commit subjects and finished TODOs (at most 14 days of work), and HANDOFF.md. The meeting receives a read-only room and returns JSON to the project memory store for evidence and agreement checks. Cleanup skips partially locked or mixed-organization Enterprise projects. For a fully locked Enterprise project it opens with the shared lock, so only that organization’s accounts and models on this Mac can attend. Personal projects use only permitted accounts. | App timer, Project info | testProjectMemoryCleanup |
| The app checks for cleanup every five minutes, and Project info can request it while idle. The cleanup chat is discarded after the meeting and the history keeps its result. Project info shows the latest meeting's date, attendees and edit counts, with a batch undo. AGENTS.md candidates are active, verified versions that predate the last three successful cleanups still in effect. A cleanup with zero changes counts as a review, and editing a decision starts the count for its new version. | main, ChatLinksApp, ProjectMemoryView | testProjectMemoryCleanup and the screens build |
| A work answer's change is reviewed once by the other member, read only, and fixed in the same turn | ChatWindow, TODOs | `testChatThroughCLI`, testPeerReview, testDocumentsProject |
| A failure in the middle of an answer (the CLI killed, out of usage with nobody left, the network, a time-out, the app quitting) keeps the reply so far as the answer (`cutOff`) in chats/*.json, saved every few seconds while written and at quit (`cancelAll`); the chat stops showing it answering (at launch too, `recoverInterrupted`), says Try again, and Try again continues from it; the files it changed are listed for Undo, also after a quit (`finishLeftOpen`) | ChatWindow (Try again), TODOs, main (quit) | `failure_recovery.swift` `testFailureRecovery` (fake CLI, no answer hooks), `testTodoFailureRecovery` |
| The 16 tool providers keep their order | ToolHub | run_mode2 stage 1 (the exact list) |
| Chat pictures from files (2026-12-01): `show_image` (PictureLink) checks the file when the AI calls it (chat folder or the answer's folders after symbolic links, a regular file of at most 25 MB that reads as an image) and says why it cannot; good ones wait per room and AI and are numbered only when the reply ends, at the marker the AI wrote, else at the end (a file the reply also links once); a reply that stopped leaves its files to be dropped. `![name](path)` stays the fallback with the same check. A local image that cannot be shown keeps its link with the reason as its title (`Pictures.keptLink`), drawn as a card with "Load picture again" on the Mac and the iPhone (`reloadPictures`: the saved answer read again against the chat's folders now, numbered after every picture of the chat). ChatGPT's and Gemini's image tool files come only from the thread / conversation the call ran in (`AnswerProgress.session`), each file taken once. Tests use the real failing shapes (spaces and ( ) without < >, %20, Korean, file://, a second folder). Done means checked by hand in the installed app on the Mac and the iPhone, not only the tests | Solo, Debate, ProjectChat (collectPictures), ChatWindow, RemotePage/PhoneAccess, ToolHub | testChatMarkdown, testPhoneServer, testToolHub |
| Skills (Skills.swift) list enabled global and current-project names and descriptions in the per-turn prompt, with a 2,000-character limit and omissions reported. Overflow prioritizes word matches, then recent edits. An enabled project entry takes precedence on a shared name. `skill_read` returns the body with the same priority warning and checks the live chat, the enabled state and the catalog path on every call. Project skills follow the project's saved Enterprise audience through `ProjectMemory.permits`. Enterprise accounts share global skills. Ollama uses the host reply loop to call the same provider. | Solo and project answers, ToolHub and AIRuntime | testSkillRead, testRunConditions (zero skills) |
| Explicit skill edits (Skills.swift): an active member answer gets `skill_save` for create and update requests or `skill_delete` for delete requests. Global content is reusable procedure, with project data stored in project scope. The organization lock keeps Enterprise chat content out of skill writes. Direct user saves adopt the skill as user-owned (`createdBy=user`), including when updating it; the lock stays as it was (only the Skills window's 🔒 switch sets it). The update history keeps the previous author for attribution and Undo. A supplemental project reviewer keeps its usual tools and can read skills, with skill writes disabled. Ollama executes at most one skill edit per answer and reuses that result if the model asks again. Delete and creation Undo preserve companion files, and a new skill cannot adopt a folder with leftover files. The optional `SkillHistoryEntry.turn` links tool changes to a reply. The stores accept `turn` on save and delete to record it and `change` on Undo to revert that history entry. | SkillLink, ChatWindow, RunConditionsApp | testSkillSave |
| The answering cloud AI can propose a reusable skill or a lasting user memory with evidence. Enterprise answers can propose skills. Settings binds to `MemoryData.autoPropose` to control user memory proposals. The proposal preference defaults to on for older memory files. Explicit requests control direct saves. Each answer and TODO shares one submission across both tools and all scopes. Global skills and user memories go into `<support>/knowledge-candidates.jsonl`, and project skills go into the matching project's JSONL inbox. The store publishes complete owner-only files using atomic replacement. One record per candidate carries its source and state. The answer's receipt can mark it dropped, and that record still counts toward both quotas. | SkillLink, MemoryLink, KnowledgeCandidates, ChatWindow, Settings | testKnowledgeCandidates, testMemory |
| Knowledge review (KnowledgeReview.swift, 회의 1/3 · 2/3): a hidden meeting of at most three cloud AIs from `meetingTeam` (one per kind first, at least two; `reviewTeam` keeps only accounts with `AutoPick.enough(.chat)`, so reviews, automatic or manual, leave the user's last 10% like chats) gets every pending candidate from non-Enterprise chats that still exist (not from projects with a saved Enterprise audience; memory candidates only while memory is on), the most similar saved skills (global and the candidate's project) and facts, and the scope rules. Its JSON list decides add, modify (an existing skill or fact) or drop per candidate; a list that does not decode applies nothing and leaves every candidate pending. Skills are saved by `meeting`, on, `isNew` and as a trial, with the meeting id as each store's history batch; as it starts the app takes the trial skills read in two different chats (`usage.json` `recentChats`) and promotes them in the same batch when it applies (`promoted`; skipped if the user undid that promotion before, or the skill is gone, locked or edited since); a global skill with a file name or measurement goes to the proposing chat's project, or is refused. Memory goes through `remember`/`change` with `MemoryItem.meeting`. Only candidates still pending when it ends count. Add never overwrites a saved name and modify keeps what the decision leaves out; a second change to the same skill or fact, or an add onto a saved name, leaves the candidate pending. A 🔒 skill (locked by the user's switch, or edited on disk: `.needsApproval`) or a fact without `meeting` (the user's; editing a review's fact in Settings clears it) is not changed: the candidate becomes `waiting`; any other skill is changed at once and the review's Undo takes it back. Similar saved skills are shown with their line breaks, so a modify keeps them. Undecided candidates stay pending. `<support>/knowledge-reviews.json` keeps attendees, candidates, outcomes, `partial` and reasons; `undo(_:)` takes the whole review back once, after checking every store first (later changes, edits on disk, unreadable files); a failure part way leaves it open to try again. Automatic idle scheduling (`runIfIdle`) is triggered from `TodoScheduler.onTick` (periodic 30-minute timer wake only) and the app's idle timer (`ChatLinksApp.reviewKnowledge`): requires `isReviewHost()` (hook for iCloud sync's review Mac, default true), no answering chat, running TODO, material import or stopping room, ≥1 unreviewed eligible pending candidate (already-shown undecided/retry candidates join the next review without re-triggering hourly or aging the 24h clock; alone they reopen one once `partialAfter` passed since the last review or attempt, so none waits forever), and ≥`minInterval` (1h, backing off exponentially up to 24h on repeated failed attempts in `knowledge-review-attempt.json`). Runs when `reviewTeam` has ≥2 cloud companies; with <2 companies waits for usage reset (logging `nextReset`, the `resetsAt` of windows under the chat threshold, to `knowledge-review.log`) until the oldest unreviewed pending candidate waits ≥`partialAfter` (24h), then runs a partial review (`partial = true`, shown in SkillsWindow) with remaining same-company accounts plus Ollama when `localEnabled` (matching `Solo.lastResort`, since Ollama defaults to off in `autoTeamPicks`; 1+ AI with `minSpeakers = 1`, while manual `run` keeps `minSpeakers = 2` and, asked by the user, runs one company's 2+ accounts as a partial review at once instead of waiting; 0 waits for the next wake). Production runs record the completion timestamp (`now: nil`), while tests may inject a fixed `now` | Skills window ([Review now], last review's Undo & partial badge), `main.swift`, `ChatLinksApp.swift`, `TodoScheduler` | testKnowledgeReview |
| Knowledge sync (연동 1/3 · 2/3 · 3/3, `KnowledgeSync.swift`, `KnowledgeMerge.swift`): with "Sync skills & memory" on (`DeviceSyncSettings.syncsKnowledge`, off by default, apart from chat sync) global skills, their on/off state, the memory profile and saved facts go to `<sync folder>/knowledge/<deviceID>/`: `changes.jsonl` (one line per add, modify, delete tombstone, enable, disable with id, time, by user/ai/meeting, base and new hash), `skills/<id>/SKILL.md` (as this Mac last wrote it) and `state.json` (what the lines add up to; a pass writes only the difference, the first pass everything once marked `initial`). Each Mac writes only its own folder (plus `device.json`: name, first and last pass, hourly at most, and `candidates.jsonl`: its global inbox rows); `knowledge/host.json` names the first Mac that turned it on (two claims at once: the earlier one), and the Mac that turned sync on first among those seen in the last 7 days rewrites it when the host is shown quiet (`wentQuiet`): its `device.json`, read here, last passed over 7 days ago (`quiet`) or says it turned sync off (`left`); none at all (no file, no folder), a stand-in, a broken file or host.json's `since` alone never hands it over (a review Mac gone for good with its folder waits for the user to remove host.json). Right before rewriting it reads host.json and that `device.json` again, and the new host holds reviews only once host.json reads back as itself. Each pass (local changes, DeviceSync's scan interval, the app coming forward) first reads the other Macs' lines past this Mac's own count per Mac (`<support>/knowledge-sync.json`, with aliases for a skill or fact made on both before syncing) and applies them on the main thread: every line's base and hash form each item's history, so a change on top of what is here applies, one this Mac went past is skipped (an undone edit X → Y → X: the later line decides), and one made beside this Mac's change from the same version is a conflict: the user's beats an AI's or a review's (the other text goes to the inbox), otherwise the later stays and both go to the inbox as one "conflict merge" candidate (`origin: "sync"`, the same id on both Macs) for the review; a later Undo restores the original id and keeps a fact’s save date, a later delete still wins, and a tombstone (a delete line, a skill tombstone) beats other changes beside it, except an AI's or a review's delete beside the user's change (the change stays; on the deleting Mac a skill comes back under a new id aliased to the old); a delete here not written out yet holds the line until the next pass; conflict candidates are kept in the cursor file with the lines they came from until the inbox takes them; on/off follows the later switch, the user's first; a SKILL.md that does not match its line yet waits (the count stays before it). Two different skills that want one name (renamed to it on one Mac while another skill has it here) both stay: the user's over an AI's, else the older version, else the smaller id keeps it (`keepsName`, the same on both Macs) and the other takes `<name>-2`, `-3`… with its text, author and 🔒 kept, plus one "name conflict merge" candidate; the renamed version's next line goes out on the other Mac's hash (`KnowledgeCursor.renamed`) so that Mac takes the new name as a change, not a conflict. A Mac's unread lines apply their deletes first (a pass writes adds first), and an item a line deletes is never the one a new item of the same name or text is merged into, so a skill or fact deleted and made again under its name stays the new one everywhere; names swapped in one pass (or a rename with a new skill in its place) take a free name until the other has left theirs (`Merger.settle`), no `-2` and no candidate. Only what cannot be read yet waits (a file not here, a skill store this Mac cannot read or write); a line refused for good (a newer app's limits, a folder in the way) goes to the inbox and the count moves on. A sync file iCloud has not downloaded yet (a `.<name>.icloud` stand-in, or `ubiquitousItemDownloadingStatus` not current; `KnowledgeSync.presence`/`fetch`) is asked for and counts as "not known yet", never "no file": that Mac's lines wait with its count kept, a pending `host.json` or `device.json` neither claims nor takes over the review Mac, and while one of this Mac's own files is pending the pass applies and writes nothing. The review Mac adds the other Macs' pending rows (`KnowledgeCandidate.origin` = that Mac) and every Mac takes a further state from the others; `KnowledgeReviewLink.isReviewHost` is the host check for automatic and manual reviews (true with sync off, false until the first pass), and the review takes rows with an `origin` without their chat, only while sync is on (`takesSynced`: a Mac that turned it off reviews its own rows only). Project skills and project memory are not synced; Enterprise skills are (DeviceSync's `includeSchool` is for chats). Locks: passes run one at a time on one serial queue, and the switch is read under a lock there, so turning sync off stops a queued pass before it writes; a line by the user saves by the user on the other Macs (the 🔒 switch is each Mac's own and does not go across). Turning sync off (or moving to another folder) leaves the folder's files, but the review Mac removes the host.json that names it and marks its `device.json` `left` (`releaseHost`; a host.json not downloaded or not removed stays, and `left` hands it over), so the next Mac to pass claims or takes over the reviews at once; a pass that read the folder left behind applies and writes nothing. Settings' Skills & Memory help says where memory is kept from this switch (3/3), and PRIVACY.md lists these files and what reaches the AIs. Trial marks (2026-12-06, memory review S2): a skill's add and modify lines carry `trial`/`trialAt` (state.json keeps `trial`); a promotion or its Undo alone goes as a modify on the same hash (older Macs take it as nothing new, and a line without the field leaves the mark); the receiving Mac sets it with `setTrial` when the latest mark any line carries is later than its own (a tie goes to regular; a skill just made there takes it; an older state.json sends each regular skill's mark once), never on a 🔒 skill or one the user made or saved there. Skill uses (2026-12-06, memory review S1, `UsageShare.swift`): usage.json stays on its Mac, but each pass may write `knowledge/<deviceID>/usage-summary.json` (global skills by id, project skills of projects without an Enterprise audience under the project's hashed folder name; each with a 12-hex hash of its name, last use, count and its chats as 12-hex sha256 hashes; never facts or notes), when the uses changed and the last write is nearly an hour old (so a change goes within the hour), or once a day; one not downloaded yet is not written over. Every read keeps the other Macs' summaries of that folder (one pending keeps the last read there), global skill ids through the cursor's aliases, and `KnowledgeReviewLink.sharedUsage` gives them to the review only while sync is on (nil while one is there but never read: no skill is up for the unused review then): the unused-skill check (`unusedSkills`, checked again with the uses at apply before a disable or merge) and the meeting's use tags take the latest use and the counts added, `readyTrials` the chats together (one chat on two Macs counts once); another Mac's global skill is the same by id only, a project skill by name hash within the same project. Tests use a throwaway sync folder and test stores | Settings (Skills & Memory card), DeviceSync.start, KnowledgeReview (host, rows from other Macs, other Macs' skill uses) | testKnowledgeSync, testKnowledgeSyncMerge, testKnowledgeSyncNameClash, testKnowledgeSyncPlaceholders, testKnowledgeSyncReviewHost, testKnowledgeSyncUsage |
| Knowledge review approval (회의 3/3, `KnowledgeApproval.swift`): each `waiting` outcome keeps a `KnowledgeProposal` (the final name/description/body or fact text, the old ones, and the skill's `contentHash` when decided) and is one Inbox item (`InboxCheck.knowledge`, Mac panel and `RemoteChats.inbox`) with the meeting's reason and a line diff; [Apply] saves by `meeting` with `approved:` that hash and the review's `batch` (the skill stays 🔒 and the user's; a fact changes through `change(meeting:)`, keeping `MemoryItem.meeting` nil), so the review's Undo takes it back too; [Reject] marks it `dropped`; a skill or fact changed since closes as `refused` without applying; each answer sets `decidedAt` and settles the candidate from `waiting`. An undone review's waiting changes leave the Inbox | Inbox panel (ChatWindow), iPhone page (`RemoteChats`, PhoneAccess) | testKnowledgeReview |
| Sub-rooms (`Delegate.swift`, SUBROOM_PLAN 4, 6, 8): the split record `splits/<main room id>.json` is written before any work tree; at most two parts with owned files that do not overlap; a card unless full auto (then "approved automatically" on the card); a sub-room gets only sub_report/sub_blocked and no push, pull, switch, branch or publish, and cannot split again; places kept for approved sub-rooms (`subWaiting`) count against other chats and TODOs; the join turn once per split; the main room's Stop stops its sub-rooms and keeps their work trees (Continue/Discard); after a restart nothing goes on by itself and each leftover is a card once; merged work trees go after the push | ChatWindow (cards), TODOs (places), ToolHub | `testDelegate` (fake AIs: two parts → reports → merges → push → cleanup, card vs full auto, overlap and a sub-room's split refused, join turn once, Stop and Continue/Discard, restart cases, project_run in line), `testToolHub` |
| The chat runs each AI with the app's run conditions | Answerer | testRunConditions (golden), testRuntimeThroughApp, mode2 "AI Face as a server the user adds" |

C1b falsification table: `docs/modules-history.md`.

Still open from C0: F7 (Space refine) is covered by the Spaces contract only; SpaceView is now in the module and in the test build,
but no app test drives a Space's change box yet.

### AIChatRecords (`app/modules/AIChatRecords/`: ChatPaths, ChatValues, RoomDocumentFiles, CollabLog, ChatStorage), step T4 (2026-11-13)
The lower layer of the chat that knows no Discussion, Route, chat window or ChatLink (the module compiles without AIChat):
`ChatPaths.dir` (chats/ in the data folder; `ChatStore.dir` takes it), the values a record holds (`ChatImage`/`ImageStore` for
<id>.assets, `RoomDocument`, `MaterialUnit`, `CollaborationTask`, `VoteBallot`, `ChatRoute`, `MeetingLink`, `SyncOrigin`,
`RemoteChat`), `RoomDocuments` (<id>.documents, dropped files, reading a document), `CollabMode`/`CollabEvent`/`CollabLog`
(collab-log.jsonl) and `ChatStorage` (the disk report). Moved with `git mv`, bodies unchanged except `ChatStore.dir` →
`ChatPaths.dir`; what leans on the chat stayed in AIChat: `SyncSnapshot` (holds turns) → `AIChat/SyncSnapshot.swift`,
`StorageLink` (chat_storage, uses ChatLink) → `AIChat/ChatStorageTool.swift`, the `extension Discussion` part of
RoomDocuments stays in `AIChat/RoomDocuments.swift` (same file name: run_mode2 C0's table). Not moved (T3: they lean on
`ChatTurn`/`Conversation`/Discussion or the chat window uses their insides): ChatRecords, DeviceSync, Memory, ChatNotes.
Depends on AIAccounts, AILocalization, AIRuntime (`NativeSessions.directory` in the report), AIWorkspace (`DiskUsage`,
`WorkspaceBackup.base`); no cycle (Workspace already uses Runtime). Users: AIChat and the App
(Settings' Storage and collaboration tabs, ChatLinksApp), each file with its own `import AIChatRecords`.

| Promise | Users | Module test (`chatrecords_contract.swift`) | User tests |
|---|---|---|---|
| Chats live in the data folder's chats/; pictures at <id>.assets/<picture id>.png, a bad picture refused and leaves no file | ChatStore, Attachments, Pictures, TodoChatsApp, ChatWindow | "chats live in …", "picture path", "bad picture refused", "a refused picture leaves no file" | chat contract (`ChatStore.dir`, pictures), mode2 attachments |
| Dropped files are copied into <id>.documents; the readable kinds are fixed | ChatWindow (drop), MaterialReader | "documents folder", "a dropped file is copied …", "readable document kinds" | mode2 materials (`RoomDocuments.read`) |
| collab-log.jsonl: old lines read and written back the same (sorted keys, ISO dates); past 2 MB the older half goes; the summary counts | Peer (ask_ai, meetings, reviews, requests), Settings' collaboration tab | "an old collab line …", "a full log keeps its newer half", "the summary line counts them" | testCollabLog |
| Disk report: a hard-linked file counts once; the parts are named | Settings' Storage, chat_storage (`StorageLink`) | "a hard-linked file counts once", "the report line names the parts" | mode2 storage, testChatTools |

Public names and why: the moved types were already public (C1a, C1b reasons). New in T4, each asked for by the compiler:
`ChatPaths`/`ChatPaths.dir` (ChatStore stays above and takes its folder from here); `RoomDocuments.extensions`
(MaterialReader checks the kinds) and `keepDropped` (ChatWindow's drop); `ChatStorage.describe` (`StorageLink` stays above);
`CollabEvent.init(at:kind:chat:…:priorCalls:seconds:skipped:)` (Swift's memberwise init is internal; Peer builds events; the fields stay
internal and the synthesized `Codable` is unchanged), `CollabLog.add`, `smallTalk(_:)`, `asksOthers(_:)` (Peer).
Internal (boundary): `CollabLog.maxBytes`, `CollabLog.file`, the `Summary` counts, `RoomDocuments.read`.
2026-12-15: `ChatImage.made` (and the init's and `ImageStore.importImage`'s `made:`): a picture drawn on this Mac keeps the
prompt and settings it used (AIRuntime's `PictureMade`), so the line under it, its Copy and the AIs' next turn know its seed.
Optional, so older records read as before (nil) and write nothing new for other pictures.

### AIIntegrations (`app/modules/AIIntegrations/`: ExternalMCP, RemoteMCP, GoogleMCP, Mendeley, MendeleyCheck, MendeleyLookup, MendeleyRegister, MendeleySavePlan, MendeleyFolders, MendeleyDocuments, MendeleyAnnotations, MendeleyReference, PaperFetch, MCPFiles, OAuthLoopback, CodexMCP, Failure), step I (2026-11-12)
The Eye and Mac control notes below (dated before 2026-12-26) describe files that moved to AIEye in C4 (see "### AIEye");
their names, promises and tests are the same there.
Google Drive (GoogleAuth, DriveLink, DriveMCP, GoogleMCP and the app's DriveUI/DriveTools) was removed on 2026-11-25, to be
made again; what the remote MCP sign-in shared with it (the `/usr/bin/security` runner, form encoding, the loopback callback)
stayed as `OAuthLoopback.swift`, internal. Made again on 2026-11-25 as `GoogleDrive.swift` (docs/GOOGLE_MCP_PLAN.md): Google's
official Drive MCP server as one outside MCP server named `gdrive`, with its own sign-in (the Mac's sign-in sheet, the project's
public iOS-type client, no secret); nothing of the removed code came back and nothing calls a Drive REST address. Renamed
`GoogleMCP.swift` on 2026-12-06 when Gmail's official MCP server (`gmail`, v1self) joined with its own login. Moved (`git mv`) from `app/macos`: ExternalMCP and RemoteMCP (outside MCP servers: the settings file,
local and remote connections, secrets, tool rules, OAuth) and CodexMCP (each Codex run switches off the account's own MCP servers; FaceLink, AI Face's own link, went in 2026-12: AI Face is a server the user adds). Depends on `AIAccounts`, `AILocalization`,
`AIRuntime` (only because `AIWorkspace`'s interface names it) and `AIWorkspace` (still declared and imported by ExternalMCP, but unused since Drive went). Not on `AIChat` or `AIProjects`; no module imports it (stage 1 checks both): the app uses it and hands the chat what it
needs through `ChatApp` (C1, unchanged).

No tool provider in the module (stage 1: no `ToolProvider`, `ToolHub` or `ToolContext` in its files). The app makes the two providers:
- `MendeleyTools.swift` (2026-11-29): the app offers tools from the module's registry and checks availability again at the
  call. Enterprise chats get library reads with `enterpriseNote`. PDF check uses the chat's attachments, and writes are
  restricted to member chats outside Enterprise. The check binds a save ID to the chat, AI, login and bytes. A write on Ask
  shows one card with its targets and changes. Irreversible changes have a warning and offer Always allow only in Settings.
  Folder tools (2026-11-29, 2/7): `folderPlan` reads first; nothing to write (a duplicate name, all already in, a refusal)
  answers without a card; else one card with `preview`, then `folderApply` with the chat's access as the gate.
  Reference tools (2026-11-29, 5/7): `mendeley_reference_check` needs no attachment; its save ID is bound to the chat, the AI
  and the paper the input names (`MendeleyReferencePlan.key`; the same paper checked again keeps its ID, another pick from the same input's list gets a new one), and
  `mendeley_reference_add` shows one card (Always allow offered) and runs `register` with the chat's access as the gate.
  Free PDF (2026-11-29, 7/7): the check passes the chat's own folder (`PaperFetch.chatFolder`) only when the add is available
  to this AI here. The add checks the fetched file and both download directories for symlinks and checks its SHA-1 through
  `current` before each write. The whole flow, the tool list and default rules: `docs/MENDELEY.md`.
  The PDF save checks the plan before and after approval. Each write checks that the chat, AI, tool rules and login still permit it.
- New `ExternalMCPTools.swift` `extension ExternalMCP: ToolProvider`: the Enterprise rule in both the list and the call (before anything
  is passed on; since 2026-11-29 read tools only, their descriptions prefixed with `enterpriseNote`), the approval card (`approve`, `isEnterprise`, tests replace them as before); the module's `call(name, arguments, approve:)`
  keeps block/ask/allow, the two-minute limit with the approval counted, the refusal text with `approvalWait`, and the remote-data note.

The app also connects `MacControl` to the per-answer screen grant in `ToolHub.swift`. Its public `enabled` checks the account
at launch and when listing or calling tools, `tools` supplies the two MCP definitions, and `perform` reads the window list
or returns an in-memory PNG and a line mapping image pixels to screen points. The app calls it on the main actor.
`WorkspaceToolLink.screenArguments` builds the screen-only CLI bridge for the app. The optional `screenTools` callback on
`WorkspaceInvocation.arguments` lets the app add that scope to a linked chat without granting its other app-side tools.
`ChatApp.run` takes the chat's screen opt-in so only regular replies and project workers can request a grant.
`RunConditions.screenTools` and its `ScreenTools` initializer let the app supply the arguments and end the grant in Answerer.
`NativeSessions.ask(persist:)` lets AIChat send context for that answer without saving a provider transcript.

Mac hands (stage 4, 2026-11-23): `MacControl.tools(_:)` now lists per account (screen on; click, drag, scroll, type and
key with mouse & keyboard on or ask; `mac_open` with open apps on or ask), so `enabled` is any of them. `callWait(_:)`
tells ToolHub how long to wait for one call (hands: a card and the user's own input; `mac_wait` up to 30 s; `mac_run` many
steps) and `slowNames` which names the bridge waits longer for; they replaced the public `handNames` (2026-12-17).

Mac control as text (2026-12-17, `MacElements.swift`, plan `docs/MAC_CONTROL_PLAN.md`): `mac_ui` lists the front window's
Accessibility elements as numbered lines (numbers last the answer; after the first list only changes), `mac_wait` waits for
an element's text in the app, `mac_screenshot` `ocr` returns Vision text lines instead of the image, `mac_click`/`mac_type`
take `element`, and `mac_run` runs up to 20 steps through the same checks (bridge: an hour, app: `runBudget` 600 s). Card ④:
a Send/Delete/Pay-like button or cmd+return-like key is asked every time even in an allowed app (one card when the app's
card is due too; refusing it leaves the app allowed). All internal (`testMacElements`, mac_elements.swift).
`perform(_:_:scope:)` takes the answer's grant so the newest screenshot's mapping, the apps allowed on a card, the
one-answer lock and Esc belong to that answer. `Session` (`init`) and `begin`/`end` are made by RunConditionsApp with the
chat's `ChatApp.ScreenAnswer` (its room for the cards, the speaker's name, `stop` = the room's run token as the Stop
button does, `note` = a line in `ChatTurn.macLog`) and ended with the grant. `Approval` (with `ended`, so the card leaves as soon as its answer stops), `approve` and `approvalWait`:
the card is the chat's `ProjectCenter.approve` (AIProjects, which this module cannot import), set by ToolHub; tests
replace it. `ProjectApproval.allowLabel` makes that card say "Allow for this answer". The rules themselves (always refused:
AI Illuminati's own windows, password fields; always asked: settings, keychain, terminals, IDEs), the coordinate
mapping, the lock, the band, Esc and the pause while the user moves stay internal (`testMacHands`, mac_hands.swift).

Eye integration (2026-12-21): AIChat's public `Discussion.recordEye(_:goal:line:)` gives the App one stable
local history room for MacControl approval cards and a separate turn per goal. No picture or audio attachments.
`EyeHands.direct(_:display:)` lets the App resolve single explicit commands through the same guarded action path.
`EyeHands.namedPoint(_:png:rect:)` lets the App verify a literal click label in a specific capture using local Vision.
`EyeHands.clickLabel(_:)` and `matchesLabel(_:at:)` let the App require a unique enabled AX control for named clicks.
`EyeHands.isPosting(_:)` tells the App when typing or dragging can invalidate its own source pixels.
`EyeTiles.context(_:in:)` lets the App request padded, integral display crops for the 2B preset.
The App needs `EyeEngine.Answer.destination` to translate the second drag point to the selected display, and
`EyeEngine.Answer.mark` (W4) to select a numbered target from `EyeMarks` without coordinate guessing.
W11 always-on vision adds `EyeEngine.Priority`, `checkpoint(_:)`, `restore(_:)`, `Fed.needKeyframe`/`skipped`, and
`priority`/`budget`/`allowMulti`/`maxTokens`/`fromCheckpoint`/`restoreAfter` options so the App keeps clean screen
memory C and branches goals without resetting vision.
`EyeHands.Action.drag` and `.openApp` route that gesture and named launches through MacControl permissions.
AIRuntime exposes `EyeEngine.Answer.prefillMS` and `decodeMS` for the App's content-free timing log.
AIIntegrations exposes `EyeScreen.start(displayID:)` for Settings' selected display and `needsUpdate(since:)`
to wake the App loop independently of raw safety versions. `EyeHands.observe(display:)` returns an opaque
`Observation` so the App can carry the original focus/front process across inference into
`guardAction(_:scope:seen:check:card:)`, which pins the target, rechecks it through MacControl and reports card waits.
The App owns the lifecycle and goal cancellation. testEye covers the policies, test_mlx_eye.py replay.
Eye turns (2026-12-22): `EyeTurns`, `EyeTurn`, `EyeStep` and `EyeOutcome` are public pure values so the App's panel
and goal loop keep one result per said or typed request (a second end is refused, `open` lists turns never ended,
`mark(_:step:_:at:)` marks one planned step);
`EyeLag` is the App's main-thread lag measurement (whether Eye needs its own app). `EyeSpeech.heard(_:)` is public
so typed requests are read like said ones, and `Heard.reply`/`.unclear` carry short answers and stalled sentences.
Eye intent (2026-12-22, W2): `EyeIntent` (`code`, `byRule`) and `EyeIntents` (`parse`, `split`, `compact`, `intent`,
`clickLabel`) are pure values turning spoken/typed clauses into intents before `EyeHands.plan(_:display:)` (`Plan`,
`Action.openURL`, `app(named:)`, `isFront(_:)`) maps rule clauses to actions, clarifying questions or refusals while
passing screen-dependent clauses to the vision model; tested by mode2 `testEyeIntent` (120-sentence table).
Eye apps (2026-12-22, W3): `EyeApps` (`shared`, `all`, `refresh`, `match`, `app(bundleID:)`, `name(for:)`, `knows`,
`askChoices`, `decompose`, `jamoDistance`), `EyeAppInfo` and `EyeAppMatch` index all installed macOS GUI apps with
Korean/English localized names, aliases and Jamo edit distance, removing the 5-app whitelist while asking on ambiguous
stems (`EyeHands.Plan.ask`); tested in mode2 `testEye`.
`EyeScreen` (`share(since:includeMoving:)`, `rects(since:unit:includeMoving:)`) and `EyeTiles`
(`share(since:excluding:)`, `rects(since:unit:excluding:)`) exclude moving tiles (10 s expiry) from background feeds
while keeping `changed(at:since:radius:)` raw for safety (W11).
Eye marks (2026-12-22, W4): `EyeMarks` (`collect`, `select`, `promptLines`, `directMatch`, `newestRow`, `parseDateRank`,
`maxCount`, `readBudget`), `EyeMark` and `EyeMarkSnapshot` collect interactive AX targets off the main thread (0.4 s
budget, OCR fallback when AX is empty), cap and number up to 25 marks as text lines with 0..1000 boxes, match unique
spoken labels directly (forbidding loose match on risky/ambiguous controls) and route `EyeHands.Action.mark` through
`EyeHands.registerMarks` and MacControl's `AXPress` + permission checks while `.unverifiedClick` always asks; tested in
mode2 `testEye`.
Eye speed and card policy (2026-12-22, W9): `EyeSpeed` (`deliberate`, `balanced`, `fast`, `moveDuration`, `typeInterval`,
`title`) configures cursor pacing and typing cadence on `MacControl.Session` (`moveDuration`, `typeInterval`, `cursorMove`,
`reaskSensitive`, `infiniteUserPause`) via `EyeHands.begin(room:speed:cursorMove:stop:note:)`; password managers and
sensitive apps re-ask every action, alert/sheet confirm buttons and icon send/trash buttons ask, Return is card-free only
in verified search/browser-address fields, and Eye sessions stay paused past 30 s while the user uses mouse/keyboard;
tested in mode2 `testEye`.
Eye full access (2026-12-26, the user's "asked once, then every permission until I stop it"): `EyeController.HandsMode`
(`off`, `askAlways`, `risky`, `full`), `handsMode`, `setHandsMode` and `handsTitle` are Settings › Eye › Hands' one menu and
the menu bar's Off; `EyeHands.fullAccess` (UserDefaults `eyeHandsFull` with the hands on) tells the menu bar it is on. `EyeHands.setFullAccess` (2026-12-27) is its one writer (Settings, the panel, the menu bar's Off and the phone's 권한 screen through `setHandsMode`), sealed like the other switches. With it
`MacControl.verdict(full:)` asks for no app but password apps, and `permit` shows no card (risky buttons, Return, dialogs,
sensitive apps, unverified points): the line a card would have asked goes to the action log and `EyeFullAccess` (the panel's
red badge; an eye.jsonl row says only risky or app). AI Illuminati's windows, password fields and the hands switched off stay
refused; the session reads the switch before every action. `MacControl.Approval.neverAuto` marks a password app's card and
every card of Eye's (its own hands setting decides) so the chat's approval timer (AIProjects `AutoApproval`) never allows them. The prompts (EyePrompt, mlx_eye SYSTEM) keep sends, deletes and
payments to what the goal asks. Tested in mode2 `testMacHands` and `testEye`, tools/tests/test_mlx_eye.py.
Eye window, minimize and Esc×2 (2026-12-22, W8): `EyeEscGuard` (two Esc presses within 1.0 s), `EyeDockEdge` (left/center/
right top snap & remembered origin), `EyeMinimizedFilter` (executes only parsed commands/stop while minimized, ignoring
ambient speech), and `MacControl.Session.doubleEscStop` (Eye sessions only; other AIs stay single-Esc); ⌘D is key-window
only (`EyeWindow.performKeyEquivalent`), never global; tested in mode2 `testEye`.
Eye voice timing, early start and steering (2026-12-22, W7): `EyeSpeech.pauseDuration(for:)` (0.45 s completed / 1.0 s
connecting / 0.8 s default), `EyeSpeech.earlyAction(clause:isApp:)` (positive reversible clauses only), `EyeVoice.clause`,
`EyeVoice.paused`, `EyeVoice.currentTurnID` (cancellable timers replacing 200 ms polling), and `EyeSteer` (`classify`,
`droppingEarly`) for mid-flight correction/append/replace and speculative `decide` on clean checkpoint C; tested in mode2
`testEye`.
Eye guidance overlays and voice answers (2026-12-22, W5+W6): `EyeIntent.styleOverlay` (voice color changes) and
`EyeSpeech.BargeIn` / `bargeInAction(speaking:aecActive:text:)` plus `EyeVoice.speak(_:)`, `stopSpeaking()`, `isSpeaking`,
`aecActive` (Voice Processing AEC playback via `AVSpeechSynthesizer.write` -> `AVAudioPlayerNode` on the listening
`AVAudioEngine` for <0.3 s barge-in, dropping mic audio while speaking when AEC is unavailable); persistent overlays live
in AIEye's `EyeOverlay.swift` (App until C5b); tested in mode2 `testEye`.
Eye voice correction (2026-12-22, W10): `EyeHearing.correct(_:apps:visibleLabels:)`, `EyeHearingResult` and `EyeHearingChange` fix common
Korean/English SpeechAnalyzer confusions ("서 애플 닷컴", "내일 열어", "샌드 버튼", "리프레시") using installed apps,
visible labels (`EyeVoice.setContextWords`), English transliteration and Jamo edit distance without touching quoted text;
`EyeTurn.corrected` / `EyeTurns.corrected(_:_:at:)` display "→ 고침: …" on line 1; tested on a 40-sentence table in
mode2 `testEye`.
Eye cloud brain, marks and ears (2026-12-22): `EyeMarks.collect(display:goal:png:limit:unnamed:)` takes the mark count
(25 local, `EyePrompt.marks` 60 cloud) and `unnamed` (also read the screen's text when no AX label has the goal's words or
their Korean/English synonyms; the cloud's steps take seconds anyway); synonym ranking and the OCR rule stay internal
(`synonyms`, `needsOCR`, tested in testEye). `EyeHands.Action.quitApp` ("사파리 꺼"): the app comes to the front through
the apps rule, then ⌘Q, which MacControl always cards. `EyeSpeech.languages` and `EyeVoice.init(language:echo:)`,
`language`, `echo`: Settings › Eye picks the transcriber's language (Korean or English) and turns Voice Processing on only
with spoken answers; `EyeVoice.setContextWords` now gives the transcriber the visible labels as contextual strings.
Eye custom instructions and multi-step verification (2026-12-22, W12+W13): `EyeInstructions` (`maxLength`, `text`,
`preferredBrowser(in:)`, `promptSuffix(for:)`) persists user preferences (rule-level browser preference + keyframe
system-prompt suffix via `EyeEngine.keyframe(..., instructions:saveCheckpoint:)`, `EyeEngine.delta(..., saveCheckpoint:)`
and `EyeEngine.Answer.keys`) without ever weakening
MacControl cards or blocks; `EyeStepState`, `EyeStepOutcome`, `EyeStepCheck` (`timeout`, `verify`, `capture`,
`failureLine`) check post-step app/title/focus/value/screen signals within 1.5 s and number step failures on line 3;
`EyeBundle.validate(_:)` permits only same-target 2-step bundles (`click/mark+type`, `cmd+l/cmd+f+type`) while keeping
per-substep AX focus and `guardAction` checks; `EyeHands.isCardFreeEarly(_:)` guards mid-speech early execution so
sensitive apps never pop approval cards during speech; tested in mode2 `testEye` and `test_mlx_eye.py`.
Eye cloud target found again (2026-12-23, 4/9): `EyeMarks.relocate(_:in:)` finds the mark a cloud answer chose (seconds
after the look) in the marks EyeRun reads again just before acting: the same label and role, the nearest box when several,
nil when gone (EyeRecovery's recoverable "target gone"). Public because it is the pure part of that step, tested in mode2
`testEyeRecovery` without a screen.

Eye of Providence (2026-12-21): `EyeScreen` (macOS 14+) streams the main display at 1x points with ScreenCaptureKit, AI
Illuminati's own windows left out, and counts a 16-point tile as changed only when its pixels differ; `versions`,
`changed(at:since:)`, `share(since:)`, `rects(since:unit:)` and `png` give the App loop what changed since the model last
looked and the pictures to send. `EyeTiles` (public, pure) is that bookkeeping, tested in mode2 testEye. `EyeHands` runs an
action (`Action`) through `MacControl.perform` with a Session of its own per goal (`begin`/`finish`, account `accountID`,
"Eye of Providence"), so every rule and card of the AIs' Mac hands applies; `MacControl.enabled` lets that account in like
Illuminati. `MacControl.Session.recheck` (asked before every event and after every card: Eye refuses when the screen changed
where the model looked) and `riskyReturn` (Return alone asks too) are public so `EyeHands`' sessions set them.
Eye's voice and the user's mouse (2026-12-21, S3): `EyeVoice` (macOS 26+) is the microphone and Apple's on-device
SpeechAnalyzer (ko_KR), started and stopped by the App while the panel is up and Eye is on; `hearing` (gray text), `heard`
(a finished sentence or a stop word, `EyeSpeech.Heard`), `said` and `failed` are how it reports. `EyeSpeech` keeps the pure
part (stop words, the pause that ends a sentence) internal for testEye. `EyeHands.isOwn` tells MacControl's own events (its
marker stays internal) from the user's, so the App's loop pauses on the user's mouse for `resumeAfter`;
`systemTakesControlSpace` reads macOS's input-source shortcut so the panel can say ⌃Space is taken.

Injected so tests need no real Keychain, network or socket (the defaults do what the app always did):
- Keychain: `MCPKeychain(run:)`, the `/usr/bin/security` runner (`SecurityTool`).
- Network: `MCPHTTP.transport` (default `live`: no redirects, nothing kept, size and time limits, SSE as it comes).
- Sockets: `OAuthLoopback.make(port, label)` (internal) returns an `OAuthCallback` (MCP's sign-in, including the registered port
  reuse); the tool socket stays ToolHub's (main.swift opens it before `ExternalMCP.shared.start()`; stage 1 checks the order).
- Local apps' servers (2026-12, docs/MCP_HOST.md, docs/AI_FACE.md): the app is an MCP host like Claude desktop. `mcp.json` is
  its host file: other apps (AI Face's Connect) write `{"mcpServers": …}` there and the app only reads it, never writes it
  (`readShared`: the user's own regular file, not group/other writable, else none of its servers runs; command servers with
  string `args`/`env` only; a name `mcp-servers.json` has wins). The data folder is watched (DispatchSource) beside the 30 s timer, so
  a Connect is in effect within moments. A new entry or one whose `fingerprint` changed waits switched off (`Status.waiting`, the inbox
  until `quietWaiting`); turning it on approves that fingerprint (`mcpHostApproved`). The fingerprint is the program without secret
  flags and their values (`program`: flags after the first plain argument whose name has a secret word as a whole word) plus every
  variable but the secret ones (`approvedEnv`): a new key (in `env` or after `--key`) keeps the approval, rules and
  `route().identity` (built from the same two); another program or variable loses the rules and Used by. Turning one on approves
  the entry the user saw (`setOn(_:_:seen:)`), nothing if the file changed meanwhile; while `mcp-servers.json` cannot be read,
  none of mcp.json's servers runs. A changed entry starts again at once, also after a refusal. `keepRunningServers()` once: the
  `ai-face` entry the old AI Face link ran (absolute python, script in AI Face's folder, not in `mcpOff`) is approved and its six
  face tools saved as always allowed (a rule the user set stays); drops `mcpAddAgain`/`mcpSharedApproved` (main-only builds) and
  saves the local servers' listed tools as always allowed (`MCPPermissions.keepLocalAllowed`), since every server now defaults to
  "reads run, the rest ask". Pasting an app's entry into Add Server… still works (the same name again is `save(_, replacing:)`).
- Stopping a stdio server follows MCP: stdin closed, SIGTERM after 2 s, SIGKILL after 2 more (`MCPSession.close`, off the caller's
  thread; `stopAll()` waits for it, side by side, as the app may exit right after).
- A server that answers `initialize` with a JSON-RPC error refused it (`MCPSession.refusal`, local and remote): its message is the
  failure, and it starts again only after a change, a switch or Reconnect, or `refusedRetryAfter` (10 min), not every 30 s.

Storage unchanged: MCP secrets "AI Illuminati MCP" in numbered chunks; `mcp-servers.json`, `mcpOff` the same keys and files (`mcp.json`
is read, never written; approvals in `mcpHostApproved`, inbox dismissals in `mcpWaitingQuiet`). The removed Drive left its keys (`driveFolders`, `pausedDriveFolders`, `driveWriteRules`, `driveWorkspaceMCP`, …), `drive.log`
and the Keychain item "AI Illuminati Google" unread; AutoGuard still keeps that item out of the CLIs' reach.

| Promise | Users | Module test (`integrations_contract.swift`) | User tests |
|---|---|---|---|
| Outside MCP: rules block/ask/allow, Enterprise chats read tools only (the user's Read mark, else the server's `readOnlyHint`), approval, secrets in chunks; a URL server's "Allow?" in a call (form elicitation) is answered allow once only after that gate (Always allow or the card), any other question stops the call | ExternalMCPTools, Settings | "an unknown outside tool is refused without asking", MCP secrets block | testExternalMCP, testRemoteMCP |
| Google Drive and Gmail: only the official Drive and Gmail (v1self) MCP servers; sign-in through the sheet with PKCE and no secret or `resource`, each server its own login with its account; Drive's pencil blocks or allows the write tools, Gmail starts with reads always allowed and the rest asking; disconnect removes the server and its login and revokes it at Google unless another Google server of the same account is still signed in; no Drive/Docs/Sheets/Slides REST address or client secret in the sources | GoogleDriveFolder, Settings (App) | none | testGoogleDrive |
| Mendeley: the user's library read tools (search, documents, details, folders, highlights and notes, BibTeX, PDF text and search); GET requests to api.mendeley.com for library reads; sign-in in the browser on the registered loopback redirect with the user's Client ID and Secret (HTTP Basic), the login in the Keychain, refreshed once when refused, signed out when the refresh fails; PDFs fetched from the 303 address without the token, read with PDFKit, kept in a capped owner-only cache; switch and per-AI "Used by"; Enterprise chats get library reads with the note; a shared registry supplies read/write/irreversible metadata and input schemas for listing, calls and Settings | MendeleyTools, ToolHub, Settings | none | testMendeley, testMendeleySave |
| Mendeley PDF check (register step 1/4, MendeleyCheck.swift): a picked file is a PDF (header and PDFKit), its SHA-1 is Mendeley's `filehash`; the paper's DOI only from the file's metadata (XMP, a DOI key, Subject) or a labelled DOI on the first page, never from references or numbered footnotes; title in the first page's largest type, authors, published/copyright year; a scan, conflicting or unlabelled DOIs leave it unsettled with choices; the library read whole (GET /documents and GET /files, every page, Link rel=next, Mendeley-Count, asked once more on a failure), no doi/filehash filter; DOIs compared normalized, title + first author + year only without a DOI; another DOI for the same title (author's version), near titles and several fits never chosen; answers same attachment / item without PDF / item with another PDF / new / review; any short or failed list is review, never new | none yet (App connects in step 2) | none | testMendeleyPDF |
| Mendeley record lookup (register step 2/4, MendeleyLookup.swift): only a DOI, a title and author names leave the Mac (GET, no body; never the PDF, its text or notes); a DOI's Crossref record first (404 = unknown), the catalog by DOI or arXiv id when Crossref has none, and for the fields Crossref left empty (same DOI only); without a DOI a Crossref bibliographic search on title and first author, then the catalog's title/author search; a DOI record naming another paper or a DOI no index knows is a choice (wrong DOI), never found; one search hit with title, first author and year is found, a missing year, same-named works or near titles ask; a preprint and its published version (Crossref is-preprint-of/has-preprint) ask; every index answering empty is the manual path (nothing filled), an index that could not be asked is a failure, never "not found"; Crossref asked once more on a failure; the chosen record checks the library again (step 1's comparison) and becomes POST /documents JSON | none yet (App connects later) | none | testMendeleyLookup |
| Mendeley PDF save in the chat (step 4/4, MendeleySavePlan.swift, App MendeleyTools.swift): saving asks by default; registered rules override defaults and `register` refuses a blocked PDF tool; the plan joins steps 1–3 and only reads: these bytes already attached = stored (shown, no card, no write); new = the looked-up record (a list to pick by number, or the user's typed title/authors/year when no index has it, never filled in); an existing item with or without another PDF (read again, said in the preview; the one card's yes covers attaching one more); a review offers the library's items by number; one existing personal folder by id or name (no group, none made); the preview names file and SHA-1, title, authors, DOI, new or existing item, other PDF, folder and before/after changes; the save checks attachment, Enterprise, consulted origin, switch, login generation and bytes before the card and again before `register`; cancel sends no requests and ends the id; a partial save keeps the id for one more card that finishes only the rest; the outcome per step for the chat (`report`) | MendeleyTools, ToolHub (slow), Settings, workspace_mcp.py (long wait for the save) | none | testMendeleySave |
| Mendeley register (step 3/4, MendeleyRegister.swift): only the confirmed save is written: the file's bytes checked against the confirmed SHA-1 and sent as read (the file is never written), the confirmed record (POST /documents JSON) or existing item, an existing personal folder (in GET /folders, no `group_id`; POST /folders/{id}/documents), the PDF with a Link to the item (POST /files; Content-Disposition stays ASCII, the UTF-8 name as `filename*`); no delete, PATCH, PUT, metadata change or folder creation; the save refused when another profile is signed in (GET /profiles/me) or the bytes changed, and stopped when someone signs in or out while it runs (`loginGeneration`: no POST with another login's token, also after a 401 refresh, and no progress note); one save at a time per profile on this Mac (flock); right before each write a fresh read (the whole library for the item, the item's and all files for the PDF, both lists counting for the item, the folder's documents) that must show it missing: the same item or the same bytes are reused, another PDF on the item asks unless step 4 confirmed adding one, the same bytes on another item, a similar item, a missing item or folder ask; progress per profile (`mendeley-saves/<profile>.json`, owner only: the item made and the confirmed record's hash, each step sending (with its time)/done), so a retry or restart skips steps marked done even while a list does not show them yet, an item kept for another record is checked again, and another account never uses it; a lost answer (timeout, dropped connection, 5xx, 2xx without id) is looked up, never sent again on a guess: found = done; not found after a timeout, 502/504 or 2xx = unclear and not sent again until a full read still misses it 10 min (`SaveLog.settle`) after the send; not found after another 5xx = failed (safe to retry); no read = unclear (the next run looks first); a 4xx or a 401 after one refresh wrote nothing; the PDF failing does not stop the folder; each step done/skipped/failed/unclear/confirm/waiting and the steps a retry may finish | none yet (App connects in step 4) | none | testMendeleyRegister |
| Mendeley folders (tools 2/7, MendeleyFolders.swift, App MendeleyTools.swift): make (POST /folders with the name only, then PATCH parent_id when a parent is given), rename or move (PATCH name/parent_id; an empty parent sends null = top level), delete (DELETE /folders/{id}, irreversible: the card counts all subfolders and the papers in it, warns when there are subfolders, says the papers stay, no Always allow), put in (POST /folders/{id}/documents, several on one card) and take out (DELETE /folders/{id}/documents/{doc}, only the link); a folder is named by id, name or path ("Field/Sub"), one shared resolver (`MendeleyFolders.pick`, also the PDF save's folder): a name several folders share asks for the path or id, a group folder (`group_id`) is refused as target or parent; reads come first (`folderPlan`) and anything with nothing to write answers without a card: the same name under the same parent gives the existing id, papers already in (or not in, for take out) are skipped, unknown papers fail, a move into itself or a subfolder and a name clash at the destination are refused, a name with / is refused; a refused card sends nothing after it; `folderApply` writes only the plan through `send` (tool rule, switch, the chat's gate, the plan's login) and reports done/skipped/failed/unclear per paper; every write is checked again on the newest list right before it is sent (a make: the name not there yet and the list readable, makes one at a time; a move: the folder and parent still there and no loop or name clash; a delete: the same subfolders and papers the card showed, else nothing is sent and a new call shows a new card); a lost answer reads the folders (or the folder's papers) again, only in the plan's login: found = done (a lost make counts only when exactly one new folder of that name appeared since the POST), not found after a timeout, 502/504 or 2xx = unclear (never sent again on a guess; the same make waits SaveLog.settle), else failed; `mendeley_folders` lists `id · path` sorted by path, group folders marked; `mendeley_pdf_check` on a stored PDF with a folder names `mendeley_folder_add` and the item id | MendeleyTools, ToolHub (slow), Settings (the rules sheet), workspace_mcp.py (long wait for the card) | none | testMendeleyFolders, testMendeleySave, testMendeley |
| Mendeley documents (tools 3/7, MendeleyDocuments.swift, App MendeleyTools.swift): change fields (PATCH /documents/{id}, `application/vnd.mendeley-document.1+json`) only of title, type (Mendeley's list), authors [{first_name, last_name}], year, source, volume, issue, pages, identifiers {doi, arxiv, pmid, isbn, issn}, keywords, tags, abstract, notes, read, starred, websites; any other field or a value of the wrong kind is refused before any read or card; an empty text or list (or null) clears a field except title, type, read, starred; identifiers are merged into the current ones (an empty one drops it), `add_tags`/`remove_tags` are merged with the current tags (case-insensitive, missing ones named on the card); the document is read first (`view=all`) and the card shows each changed field before → after (a field changes when its value as JSON does, not its shown text, so markup in notes or a split tag still counts; unchanged fields are not sent; nothing changed = no card); right before the PATCH it is read again and a different `last_modified` sends nothing (called within the second of `last_modified`, it waits that second out and reads again, as the header has whole seconds); the PATCH carries If-Unmodified-Since (last_modified rounded up to the second, HTTP date) and a 412 writes nothing and asks for a new call; a lost answer is settled by reading the fields back; trash (POST /documents/{id}/trash, several on one card, "can be restored"), the trash list (`mendeley_trash`, GET /trash, `line()` format, read and Always allow), restore (POST /trash/{id}/restore); delete for good (irreversible, no Always allow, the card marks each item [library]/[trash] and points to the trash; DELETE /documents/{id}, or DELETE /trash/{id} for an item in the trash) and one attached PDF (irreversible; another kind of file is refused before the card; the card names file, size and document; DELETE /files/{id}); items already where they should be are skipped, unknown ones fail, an item that moved after the card is not touched; an item whose file list cannot be read is not trashed or deleted (its cached PDFs would stay); a 404 or lost answer looks in the library and the trash, only in the plan's login; after an item is trashed or deleted its cached PDFs (`mendeley-pdfs/<file>.pdf`) and every profile's save progress on it (`SaveLog.forget`: entries whose item or key names it) are dropped, after a file delete only that PDF and the PDF step of the saves that sent it (its id, or its hash in the key or the file step), so the next PDF save never reuses an item that is gone; a refused card sends nothing; Enterprise and side chats get no document write | MendeleyTools, ToolHub (slow), Settings (the rules sheet), workspace_mcp.py (long wait for the card) | none | testMendeleyDocuments, testMendeleyFolders, testMendeleySave, testMendeley |
| Mendeley notes and highlights (tools 4/7, MendeleyAnnotations.swift, App MendeleyTools.swift): add a document note (POST /annotations, `application/vnd.mendeley-annotation.1+json`, document_id, text and privacy_level always `private`, no positions, no `type` (not a documented field), the text as given, nothing added to mark it as the AI's: the card shows it); highlight a quote in the attached PDF (PDFKit, the document's first PDF or `file_id`): found in each page's text with case and spacing ignored, found nowhere or more than once = nothing written and no card, the answer lists p.N and the text around each hit (or where its first words are), `page` narrows it; one box per line (`selectionsByLine`), PDF points from the page's lower left (`top_left` = minX/maxY, `bottom_right` = maxX/minY, the reader `highlighted` reads them so first), written only when those boxes read back give the quote; `filehash` = the downloaded bytes' SHA-1, refused when Mendeley lists another hash (a cached PDF with another hash is fetched again); color yellow (default), green, blue, red, purple, #RRGGBB or {r,g,b} 0–255; optional comment as the highlight's text; private; a note with the same text or a highlight with the same boxes already there = no card; change text or color (PATCH /annotations/{id}, only what changes, before → after on the card; a document note has no color and cannot be emptied); delete (irreversible, no Always allow, the card shows the note's text or the highlighted sentence; DELETE /annotations/{id}); right before each write it is read again: a POST is skipped when the same note or highlight appeared, a PATCH or DELETE sends nothing when text, color, positions, privacy, filehash or last_modified changed after the card; a lost answer is settled by reading in the plan's login (a new matching annotation, the fields back, a 404), else unclear (never sent again on a guess); a refused card sends nothing; `mendeley_annotations` starts each line with the annotation id; Enterprise and side chats get no annotation write | MendeleyTools, ToolHub (slow), Settings (the rules sheet), workspace_mcp.py (long wait for the card) | none | testMendeleyAnnotations, testMendeleyDocuments, testMendeley |
| Mendeley reference (tools 5/7, MendeleyReference.swift, App MendeleyTools.swift): `mendeley_reference_check` (read, allowed by default, member chats outside Enterprise as the PDF check) takes a DOI (any case, `doi:`, doi.org), an arXiv link, `arXiv:` id, DataCite DOI or bare id (base id for matching, explicit version for PDF retrieval, old ids too), a PMID (`PMID:`, PubMed link, bare digits), a PMC id or link, a publisher's link (the DOI in its address, trailing views like /full, /abstract, /pdf dropped, never from a doi.org path; with none in the address its page's citation tags, 7/7; no DOI = input needed) or one reference line; the record comes from step 2's `lookup` (a DOI or arXiv DataCite DOI through Crossref then the catalog), a PMID or PMC id through Europe PMC's search (GET, the id only; only the record for that id) and then `lookup` (in a choice only the candidate with Europe PMC's DOI carries the PMID), a reference line through Crossref's `query.bibliographic` with the whole line (`crossrefSearch(bibliographic:)`): taken alone only when exactly one hit's title, first author and year are all in the line and no other hit's title is, then that DOI's own record; else a numbered choice; the user's title, authors and year (`MendeleyAsk.paper`) when no index has it, never filled in; the library is compared without the file list (`compare(files: false)`): the same DOI (normalized, case ignored), arXiv id or PMID (`relation(pmid:)`) is in the library (the document id and `mendeley_folder_add` named; one such item wins over similar ones, also right before the write), a near title asks with the items and a last "another paper, a new item" number, two same items ask; the answer starts with `결과: 있음/없음/선택 필요/입력 필요`; a ready answer lists the fields POST /documents carries (title, authors, year, type, source, identifiers doi/arxiv/pmid, websites = the user's link unless doi.org, and the DOI's doi.org address) and a save ID; numbers mean only the list shown to that chat and AI for that input; `mendeley_reference_add` (write, Ask by default, Always allow on the card, one card per save ID, no batch) checks the chat's access, the switch, the rule and the login before the card and again before `register` (no request at all when refused); `MendeleySave` without `file`/`sha1` sends only POST /documents (the PDF step `.skipped(noPDF)`, no file list read, the save's tool `mendeley_reference_add` for the gate and `send`), its progress key `ref|doi:<lower-case DOI>` (else arXiv, PMID, normalized title + year), so another check or save ID of the same paper shares one progress and one item; the lost-answer rules stay (unclear, no resend within `SaveLog.settle`, looked up first); an item this progress made is read by its id first even when the record sent differs (another link), so a lagging list never adds it twice; one later gone (404) is looked for again and may be added anew (a PDF save still asks); a "new item beside a similar one" pick lets only the first send through the similar item, never a resend; the report says what was sent, not what Mendeley adds on its side | MendeleyTools, ToolHub (slow), Settings (the rules sheet), workspace_mcp.py (long wait for the card) | none | testMendeleyReference, testMendeleyRegister, testMendeleySave, testMendeley |
| Free PDF finder and downloader (tools 6/7, PaperFetch.swift; 7/7 joins it to the save): the app fetches, never the AI, and only the user's link or DOI and what the indexes name for that DOI: arXiv (`https://arxiv.org/pdf/<id>`, also from the 10.48550/arXiv DOI), Europe PMC (a PMC id's `?pdf=render`, its REST search by DOI: the PMC id only when Europe PMC holds the text, `fullTextUrlList` PDFs marked OA/free), Crossref's `link[]` with content-type application/pdf (text-mining ones last), the landing page's `citation_pdf_url`, OpenAlex's `best_oa_location.pdf_url` (one work by DOI needs no key or email: help.openalex.org/api/authentication, 2026-11-29); for a published DOI, arXiv URLs are tried after the other PDF sources; no Unpaywall (it wants the user's email on every request); an index's http address is asked over https, any other scheme dropped; every hop: https only, no user:password, no local name (localhost, .localhost, .local), the host resolved and refused when any address is loopback, private, CGNAT, link-local, ULA, unspecified, multicast or reserved (also inside ::ffff: and 64:ff9b::), up to 5 redirects handled one at a time by PaperFetch; system curl connects only to each hop's verified public addresses and validates TLS for the URL's hostname, with proxies, user config and automatic redirects disabled; 60 s for the whole fetch, 100 MB streamed (stopped past it), no cookies or stored credentials, `User-Agent: AI-Illuminati/<version>` (no mailto); a PDF only when %PDF- is in the first 1 KB and PDFKit opens it (Content-Type is not trusted); 403, 429, `cf-mitigated` or a bot-check/login page = blocked by publisher, never worked around; a page is read up to 2 MB for its meta tags only (scripts and comments removed first, attributes in any order and quoting, HTML entities, `<base href>`, relative to the address reached; DOI from citation_doi, prism.doi, dc.identifier and the like); kept as `<chat folder>/downloads/mendeley/<first 12 of SHA-1>.pdf` (owner only, never a name from the URL; the same bytes keep their one file); `chatFolder(room:roots:)` picks the chat's own folder (`chats/<room>.work/files`) from a tool call's roots | MendeleyReference, MendeleyTools (7/7) | none | testPaperFetch, testMendeleyReference |
| Mendeley free PDF with the record (tools 7/7, MendeleyReference.swift + PaperFetch, App MendeleyTools.swift): a publisher's link is read once with `PaperFetch.meta` (its citation DOI takes precedence over a DOI in the URL path; an arXiv DataCite DOI becomes the arXiv id; a link that is the PDF itself is fetched and its settled DOI or title, first author and year are looked up; the arXiv abstract page provides metadata for an explicit version or when the indexes lack the record; a page with a title and authors but no DOI is looked up like a typed title, never taken as the user's; the page's failure is said in the "found no DOI" answer); only in the chat's own folder and while `mendeley_reference_add`, `mendeley_save_pdf` and `mendeley_pdf_check` are unblocked, for a paper not in the library or an item with no PDF (`GET /files?document_id`; an item with a PDF = nothing to write), `PaperFetch.candidates` (the page already read is not asked again) are downloaded in order, at most `pdfTime` (75 s) for all, and each PDF is read with the PDF check's reader (`identify`) and judged (`fit`) until one matches: the file's settled DOI is the record's (or the arXiv DOI of an arXiv record) = same; the record's arXiv or has-preprint DOI, or an otherwise unlinked arXiv stamp with a matching title and first author = preprint (marked in the preview; the record stays the published one); another DOI, another title, a scan, or a fitting title with no readable first author = not used, the reason shown with a record-only preview if no other candidate matches; with no DOI the normalized title and first author must match and the PDF check must have no unresolved DOI or title alternatives; a matching PDF from an arXiv address is marked as a preprint for a published record; when it prints both the publication DOI and an arXiv stamp, the pair is accepted with a known preprint link or a matching arXiv URL, title and first author (an arXiv source must agree with the stamp); every failure is named per host (`fetchReason`: publisher refused for 403/429/bot check, HTTP status, not a PDF, timeout, …) or "no free PDF address"; with no PDF the preview says to download it and attach it (`mendeley_pdf_check` → `mendeley_save_pdf`); the preview lists the record, the library state, `PDF: <source> · <size> · SHA-1 <12>` or `PDF: no free PDF — why`, and what is written (new item + PDF, new item, or the PDF only on the existing item: `결과: 있음 (PDF 없음)`); `MendeleySave.reference` keeps the save under `mendeley_reference_add` (its rule, switch and `send`, the PDF and folder steps too), `register` writes document → file (or only file on `.existing`) after reading the file again against the SHA-1; reference saves match the document by bibliographic identity and check the file hash separately, including when reusing an existing record while the list lags; `current` also refuses a file that is no longer a plain file with those bytes or a blocked PDF save, and the app refuses one outside this chat folder's `downloads/mendeley`; the bridge waits 3610 s for the check (it may fetch) | MendeleyTools, ToolHub (slow), workspace_mcp.py (long wait) | none | testMendeleyReference, testPaperFetch, testMendeleyRegister, testMendeleySave |
| AI Face and other local apps: mcp.json is the host file, read never written, watched; a new or changed program waits switched off (inbox) until turned on; a new key (env or `--key`) keeps switch, rules, Used by and `identity`; a changed command or PATH asks again and resets rules; the user's own name wins; a loose or broken file runs none; once at the update the old link's AI Face entry stays approved with its face tools allowed; a pasted entry still works (same name replaces, keeping settings); a refused `initialize` is a failure with the server's words, not restarted every 30 s but at once after the entry changes; Codex runs switch off every configured server | ExternalMCP, Settings, ExternalMCPTools (inbox), main.swift, RunConditionsApp and AssistantApp (`CodexMCP.off`) | the mcp.json and Codex blocks | mode2 "AI Face as an mcp.json server", testExternalMCP |

Public names and why (found by the compiler: a script opened what an app file asked for, the rest by hand for the contract test):
- What the app's screens and providers use: `ExternalMCP` (settings, status, sign-in, rules, `tools`, `active`, `slowTools`, `call(…approve:)`, `approvalWait`, `stopAll`, `State`,
  `Approval` and `notAllowed(_:_:)` (2026-12-19: `approve` says how the card ended, refused, timed out or not shown, and the
  AI gets the matching words, so a refusal is not read as a timeout; ToolHub's assistant card uses the same words; the
  app maps `AskLink.Outcome` to it in `ToolHub.approval` because this module cannot import AIProjects),
  `Status`; per AI: `isOn(_:account:)`, `usedBy`, `setUsed`, `tools(for:)` and `call`'s `account`, so the MCP screen's
  "Used by" menu and ExternalMCPTools filter by the answering account, `ToolContext.asker`, on top of the shared switch;
  `tools(for:readOnly:)`, `call(…readOnly:…)`, `setReadOnly` and `Status.declaredReadOnly` (2026-11-29): Enterprise chats get
  only read tools, and the tools sheet's Read checkbox marks a tool the server leaves unmarked, or takes a server's mark off), `MCPServerEntry` (Settings' editor), `MCPToolRule`, `MCPSecrets` (`store`, `header`, `clientSecret`), `MCPSession.Failure`
  (Settings shows its message; `MCPSession` itself is public only to hold it). 2026-12: `MCPServerEntry.shownCommand` (the
  editor's Replace question and a row's hover hide a key in the arguments), `keepRunningServers()` (main.swift, once at the
  update), `sharedFile`, `MCPServerEntry.shared`, `sharedError`, `sharedSkipped`, `Status.waiting` (Settings' "Added by other apps
  (mcp.json)" card: its rows without Edit or Delete, Show in Finder, why the file or a name is not used, the Turn On question),
  `Status.inbox` and `quietWaiting(_:)` (the inbox item for a waiting server, which the App builds, and its Remove),
  `setOn(_:_:seen:)` and `MCPServerEntry.shownEnvironment` (the Turn On question shows the command and variables, secrets hidden,
  and approves only that entry), `moveSolo(_:from:to:)`
  (AssistantApp moves AI Face's "@app" solo column to the server once), `CodexMCP.off(_:)` (RunConditionsApp and AssistantApp
  switch off Codex's own MCP servers per run).
- `DriveCleanup.start()` (2026-11-25): main.swift calls it once at start, so an app updated from a version with Google Drive
  removes its settings, `drive.log` and Keychain login (revoked at Google first); only with the real settings, retried while
  the Keychain fails. `run(defaults:folder:security:revoke:)` stays internal (testDriveCleanup, mode2).
- `Mendeley` (2026-11-29): MendeleyTools and Settings use `shared`, `name`, `active`, `tools(for:)`, `call(_:_:account:)`,
  the switch (`isOn`/`setOn`) and "Used by" (`usedBy`/`setUsed`). `toolNames` lists the library reads for existing callers.
  `clientID`/`redirect`/`hasSecret`/`defaultRedirect`/`setClient` serve the setup sheet, and `signIn`/`disconnect`/`signingIn`/`error`/`signedIn`
  serve the row. Sign-in, requests, text formatting and the PDF cache stay internal (testMendeley, mode2).
- `MendeleyPDF` and `Mendeley.checkPDF(at:as:)` (2026-11-29, register step 1/4): the app's coming step that hands over the PDF the user
  picked in a chat needs the answer (`MendeleyPDF.Check`: same attachment, item without PDF, item with another PDF, new, review with
  `Review` and `Match` for the screen) and what the file says (`sha1`, `paper`, `doiChoices`, `titleChoices`, `scanned`, `settled`), and
  gives back the user's pick or typing as a `MendeleyPDF.Paper` (its `init`). Reading the PDF (`identify`), the whole-list reads
  (`whole`), the comparison and DOI form (`relation`, `doi`) stay internal (testMendeleyPDF, mode2).
- `MendeleyBib`, `Mendeley.lookup(_:)` and `Mendeley.recheck(_:with:)` (2026-11-29, register step 2/4): the app's coming register step
  shows the outcome (`Outcome`: found, choose with `Reason`, manual, failed) and each `Record`'s values, `origin`, `evidence`,
  `fromCatalog`, version relations and per-field `Agreement` for the user's pick, checks the library again with the pick (`recheck`),
  takes the user's typing when nothing was found (`Record.typed`, `Author.init`) and posts `Record.document` in step 3. The Crossref
  and catalog requests and parsing (`crossrefWork`, `crossrefSearch`, `catalogDOI`, `catalogSearch`, `crossrefRecord`,
  `catalogRecord`) and the comparison (`agreement`) stay internal (testMendeleyLookup, mode2).
- `MendeleySave`, `MendeleySaved`, `Mendeley.profileID()` and `Mendeley.register(_:)` (2026-11-29, register step 3/4): step 4's
  screen opens a save with what the user confirmed (`MendeleySave.init`: file, `sha1`, the profile it was checked in from `profileID`,
  `Target` new record or existing item, folder, `addPDF` when they said yes to a second PDF), runs it and shows each step's `Outcome`,
  the item (`document`), a `problem` that stopped it before any step, and which steps a retry may finish (`retry`). The progress file
  (`SaveLog`), the reads before and after a write (`look`, `exists`), `send` and `disposition` stay internal (testMendeleyRegister, mode2).
- `Mendeley.toolDefinitions` and `Tool` let Settings list and group the registry. `Tool.name` identifies the permission row,
  `Tool.summary` localizes its one-line description, and `Tool.kind` groups the rows and selects the approval card behavior.
  `ToolKind` enumerates sections and controls the card: `.read` allows by default, `.write` asks by default, and
  `.irreversible` asks and warns without a persistent grant button. `tools(for:member:enterprise:)` supplies the list allowed
  in the answering AI's chat, and `availableTool(_:for:member:enterprise:)` applies the same filters before handling a call
  and counts available tools in Settings. `checkTool` and `saveTool` identify the PDF-specific handlers.
  `allToolNames` lets ToolHub mark Mendeley tools as slow. `rule(_:)` and `setRule(_:_:)` let the sheet and approval card
  check or change the tool rule. Stored rules take priority over defaults. The shared `send` and its response classification stay
  internal. See testMendeley, testMendeleySave and testMendeleyRegister.
- `MendeleyFolderPlan` (`title`, `preview`, `ready`), `Mendeley.folderTools`, `folderPlan(_:_:)`, `folderApply(_:still:)` (2026-11-29,
  tools 2/7): MendeleyTools sends the folder tools to their own handler (`folderTools`), reads the plan before any card
  (`folderPlan`), shows `title` and `preview` on the card only when `ready`, and runs `folderApply` with the chat's access asked again
  before every write. The folder resolver and tree (`MendeleyFolders`), the plan's change and per-paper outcomes stay internal
  (testMendeleyFolders, mode2).
- `MendeleyDocumentPlan` (`title`, `preview`, `ready`), `Mendeley.documentTools`, `documentPlan(_:_:)`, `documentApply(_:still:)`
  (2026-11-29, tools 3/7): the same handler as the folder tools (MendeleyTools' `planned`) for the document writes (update, trash,
  restore, delete, file delete): it reads the plan before any card, shows `title` and `preview` only when `ready`, and runs
  `documentApply` with the chat's access asked again before every write. Field checks, the merges, If-Unmodified-Since, the
  per-item outcomes and forgetting the cache and save progress stay internal (testMendeleyDocuments, mode2).
- `MendeleyAnnotationPlan` (`title`, `preview`, `ready`), `Mendeley.annotationTools`, `annotationPlan(_:_:)`, `annotationApply(_:still:)`
  (2026-11-29, tools 4/7): the same handler as the folder and document tools (MendeleyTools' `planned`) for notes and highlights (add a
  note, add a highlight, change, delete): it reads the plan before any card, shows `title` and `preview` only when `ready`, and runs
  `annotationApply` with the chat's access asked again before every write. Finding the quote, the boxes, colors and the per-write checks
  stay internal (testMendeleyAnnotations, mode2).
- `MendeleyPlan`, `MendeleyAsk`, `Mendeley.plan(_:_:)`, `current(_:)`, `report(_:)`, `savesPDFs()` (2026-11-29,
  register step 4/4): MendeleyTools turns a chat's attached PDF and what the user picked or typed (`MendeleyAsk.init`) into the
  preview the chat and the card show (`preview`, `stage`, `sha1`, `file`) and the `save` Allow runs, checks right before the
  write that it still holds (`current`), and shows the outcome (`report`); `savesPDFs()` tells the preview whether it can issue a save ID.
  The offered list per file, the line and reason texts (`recordLine`, `reason`, `review`) and the typed-name split (`author`)
  stay internal (testMendeleySave, mode2). Review fixes: `MendeleyAsk.scope` (the chat and AI a numbered list was shown to, so a
  number from another chat never picks from it) and `register(_:still:)` (the app's own rules, Enterprise lock and attachment,
  asked again right before every write together with the switch, tool rules and pinned login).
- `MendeleyReferencePlan` (`input`, `key`, `stage`, `save`, `preview`, `sent`), `Mendeley.referencePlan(_:_:)`, `current(_:)` for it,
  `referenceCheckTool`/`referenceAddTool` (2026-11-29, tools 5/7): MendeleyTools turns the user's DOI, link or reference line and
  their pick or typing (`MendeleyAsk`) into the answer and card text (`preview`, `stage`), binds the save ID to `key`, runs `save`
  through `register` after checking it still holds (`current`) and reports the fields it sent (`sent`); the tool names route the
  calls. `MendeleySave.file`/`sha1` became optional (no file = the record only) and `MendeleyBib.Record` gained `pmid` and
  `websites` (sent in POST /documents). The input reading (`named`), Europe PMC, the citation match, the pick list and the progress
  key (`referenceKey`) stay internal (testMendeleyReference, mode2).
- `PaperFetch` (`meta(_:)`, `candidates(doi:arxiv:pmcid:landing:)`, `download(_:into:)`, `chatFolder(room:roots:)`), `LandingMeta` and
  `FetchFailure` (2026-11-29, tools 6/7): 7/7's MendeleyTools reads a landing page's DOI and PDF link, asks the open-access indexes
  for free PDF addresses in order and fetches one into the chat's own folder (taking the room and roots from its ToolContext, as
  this module holds no tool provider), and tells the user why none came (`FetchFailure`: each case is a reason to show, nothing is
  retried around it). The resolver and transport (`resolver`, `transport`, `Hop`), the address checks (`check`, `blocked(ip:)`),
  the redirect loop (`fetch`), the meta parser (`parse`, `entities`) and the index readers stay internal (testPaperFetch, mode2).
- `MCPFiles.keep(_:in:)` (2026-12-09, paper plan P1): the App's ExternalMCP tool provider passes each outside MCP result and the
  chat's own folder (`PaperFetch.chatFolder`); a base64 file body over 16 KB (a text item's JSON `content`/`data`/`blob`, as
  Drive's download_file_content returns, only when the JSON names a `mimeType`, or an embedded resource's `blob`; strict base64,
  at most 200 MB; a symlinked `downloads`, `mcp` or file is refused) is written once as
  `downloads/mcp/<safe title>-<SHA-1 8>.<ext>` (owner only) and replaced by `savedTo`, `bytes` and a note, so exported decks and
  PDFs reach read_document. No chat folder, a small body or text that is not base64: the result is unchanged. `save`,
  `safeName` and the limits stay internal (testMCPFiles, mode2).
- `Mendeley.referencePlan(_:_:folder:)`, `MendeleyReferencePlan.file`, `MendeleyReferencePlan.sha1` (2026-11-29, tools 7/7):
  MendeleyTools hands the chat's own folder to the check, which fetches the free PDF there (`folder`; nil = the record only),
  and checks before the add that the file the preview named (`file`) is still in that folder's downloads/mendeley; `sha1` is
  what the preview showed. The page read, the candidate loop, the fit check (`fit`, `Expected`, `Fetched`), the failure texts and
  `MendeleySave.reference` stay internal (testMendeleyReference, mode2).
- `GoogleMCP` (2026-11-25 as `GoogleDrive`, 2026-12-06 with Gmail): the app's Google servers `drive` and `gmail` (`all`).
  Shared folders' Google Drive row (App, GoogleDriveFolder.swift) and Settings → MCP need `server`/`title` (the outside MCP
  name and what to show), `builtIn` (which added entries are the app's own, listed under Built in), `connect`/`disconnect`
  (the + menu, Gmail's Sign In, "Sign In Again", right-click), `signingIn`/`error`/`connectedAt`/`account` (what the rows
  show), `setWritable`/`isWritable` (Drive's pencil). The sign-in itself (`run`, `of`, the sheet, `present`/`post`/`revoke`
  for tests, the client ID, addresses, scopes and first rules) stays internal (testGoogleDrive, mode2).
- The assistant's tool table (2026-12-07, docs/ASSISTANT.md "Tool table"): `MCPSoloRule` and `Status.solo` are the
  "비서 혼자일 때" column, `ExternalMCP.soloRule`/`setSolo` save it (also for the app's own tools, "@app", and Mendeley's,
  `Mendeley.soloServer`/`setSolo`); `usedByAssistant`/`setUsedByAssistant`/`Status.assistant` are the assistant's line in
  "쓰는 AI"; `marksOutside`/`setMarksOutside`/`Status.outside` the server's "외부 글" mark (every server by default since
  2026-12-07; `keepOwnPageMarks` saved Notion's and Drive's old default once; `knows` and `savedServer(host:)` let the App tell an
  added source's server is gone and find the Notion server to move the old settings to); `setRules` saves several rules with
  one rebuild; `allowAsking` and `resetRules` (and `Mendeley.allowAsking`/`resetRules`) are the sheets' [모두 항상 허용] and
  [기본값] and return how many changed; `route(_:)`, `server(of:)` and `statusNow` (the last status, for threads other than
  main) let the App's gate read a tool's rule, read mark, destructive hint (`Status.destructive` for a blocked one) and `identity`
  (server and tool definition, checked before an approved exact-call card runs). (testExternalMCP, testMendeley, mode2)
- The injection points (for the contract test, and they say what may be replaced): `MCPSecretStore`, `MCPKeychain(run:)`.
- Internal (stage 2 checks three): `CodexMCP.servers`, `ExternalMCP.retryAfter`/`refusedRetryAfter`, `MCPSession.refusal`, `OAuthLoopback`/`OAuthCallback`/`SecurityTool`/
  `FormEncoding`, `ExternalMCP.callTimeout`, `MCPHTTP`, `RemoteMCPSession`, `MCPOAuth`, `MCPPermissions`, `MCPFileSecrets`. mode2
  reaches them with `@testable import AIIntegrations`.

App edits besides imports: main.swift opens ToolHub's socket before `ExternalMCP.shared.start()`;
the provider extension (`@retroactive`: the conformance is the app's on purpose). Previews import the module.

I falsification table: `docs/modules-history.md`.

Eye loop moved down (2026-12-22, plan step E, `EyeRun.swift`, `EyeBrain.swift`): the goal loop, screen updates, timing and
limits left `app/macos/EyeApp.swift` (2,248 → 929 lines) for AIIntegrations, which still imports no AIRuntime. Public:
`EyeBrain` (the App supplies the local engine's start/stop, screen memory and decisions; `LocalEyeBrain` adapts
EyeEngine), `EyeProfile` (the current model's budget, contextCrop and rekeyShare from `EyeEngine.profile`), `EyePriority`
(background, app change, speech and pre-action feeds), `EyeFeed` (tokens, timing, tile scale, skip and re-key flags),
`EyeAnswer` (the proposed action, target, validity and timings for the existing checks), `EyeFailure` (the model's error
words), `EyeRun` and `EyeRun.State` (runs a goal; the phase and failure the panel and settings show), `EyeRunHost` (live App
settings, chat, voice, UI events and the cloud calls) and `EyeRunOverlay` (App-owned overlay windows, gone in C5b, and the last pointed
target). The cloud brain stays an App call per step (account choice and CLI cancellation, no checkpoints). These seams are
where a later Eye helper app would cut. Tested in testEye, testEyeIntent, testMacHands, testMacElements.
`EyeRunHost.decideCloud` (2026-12-23, 6/9) gives a call's answers in order, never empty: the loop keeps the later lines in
`EyeGoalState.queue` (internal) and runs them one by one, each through the 4/9 relocate, guardAction and verifyStep, while
the line before changed no more than 2% of the screen outside its point, control box and focused field (`EyeLineCheck`,
`EyeScreen.share(since:outside:)`, internal) and was confirmed; otherwise the rest is dropped, the model reads "Did: …;
screen changed, rest dropped." and looks again; a point-based line still needs its point unchanged since the call.
`EyeRun.cloudLimit` now counts calls (8 a goal), with 20 actions at the setting's 15 (a lower setting caps the actions).
`EyeRun.goalLimits` (actions, waits, calls of a goal) is public so Settings shows the cloud's real caps beside the
setting. testEyeCloudCLI's testEyeLines drives it with a fake brain.
`EyeReached` and `EyeRunHost.verifyCloud` (2026-12-23, 9/9): after a cloud `done`, when an action ran in the goal and it
is no question or guidance, the loop settles, takes a new screenshot and asks the App (EyeCloud.check, same account and
model) whether the goal is reached. Not reached: the model reads "Not done yet: <why>" and the loop goes on; reached, a
failure, a timeout or a cancel: done. Two checks a goal (`EyeGoalState.check`/`checked`, internal), each under the goal's
cap of calls; a later done is believed. The local model is never checked. Public because the App answers the call;
testEyeDoneCheck drives it with the fake CLI and a fake brain. `EyeTiming` and `EyeLagRow` (internal) moved from
`EyeRun.swift` to `EyeTiming.swift` to keep the loop file under its size cap.
`EyePrompt` (2026-12-25, 25/40, moved from AIRuntime's EyeCloud: `prompt`, `fits`, `checkPrompt`, `reached`,
`LineFeed` (`init(screen:started:give:)`, `read`, `whole`), `shrunk`, `marks`, `timeout`, `checkTimeout`): Eye's cloud
prompt and its reply reader, which now make `EyeAnswer` and `EyeReached` (now Equatable) directly, so Eye never reads the
engine's answer type for a cloud step; `parse`, `parseAll`, `lines`, `object`, `answer`, `web`, `most`, `alone`, `last` and `longest`
stay internal. `LineFeed` reads one reply: finished lines as Claude writes them (`read`, each line's answers given once)
and the whole at the end (`whole`, the given ones first), timed from its `started` (before the picture is shrunk, as
the step's time always was). Public because the App hands them to EyeCloud's call until 27/40 calls ModelHub instead.
`EyeBench` (2026-12-25, 25/40: `Tag`, `tag`, `benchNote`, `score`): the 2026-12 bench keyed by words of the model's name (no
provider named); `score(_:accurate:)` (nil unmeasured; fast: the quickest step, accurate: the most right, then the quickest,
so Auto's orders Haiku before Luna and Sonnet, Terra, Sol stay) is what 26/40 passes as `ModelAsk.score`. Public because the App's
Eye menu shows the tags and tooltips. Both tested in testEye and testEyeCloudCLI (same inputs and expectations as before).
`EyeAppLink` (2026-12-26, 28/40 C3: `eyeSource`, `eyeRun(_:)`, `recordEye(_:goal:line:)`, `eyeChatBusy`, `openEyeModels()`,
`eyeChanged(on:)`): what the App's EyeController reads from the app, in place of its five closures (`cloudSource`, `record`,
`chatBusy`, `openModels`, `onState`) and its call of the App's `RunConditions.app` for a cloud step (`cloudRun` now adds
the plain prefix to the link's `base`); AppDelegate implements it and sets `EyeController.link` at start, so the controller
names no other App type and can leave App with this file (AIEye). `Usage` and `Run` are primary associated types because
AIIntegrations imports no AIRuntime (`AIUsage`, `RunConditions`); the App's link is
`EyeAppLink<[String: AIUsage], RunConditions>`. EyeRunHost's
`record`/`chatBusy` stay and read the link. Public because the App implements it; tests use a closure link
(`TestEyeLink`). Tested in testEye and testEyeCloudCLI.
Eye's model menu (2026-12-24): the user picks Auto · fast, Auto · accurate, one cloud account's model or a local model
(the App's `EyeModelChoice`, since 26/40 the eye.step role's `ModelChoice`). `EyeRunHost.fallBackToLocal` became `cloudUnavailable` (the App decides: Auto moves to the
local model, a picked model stops and nothing else is called), with `cloudFailed` (a model that needs usage credits is
greyed out; true when Auto has another one, so the loop looks again), `verifyBlocked` (the done's account lost the screen
since the step: the goal fails as not checked instead of believing the done) and `modelTitle` (the step's model, or
Auto's move "Haiku 못 씀(…) → Luna"), which the loop records in the turn (`EyeTurn.model`, `EyeTurns.judged`) for the
panel's result line. `EyeRun.quiet` (no goal, question, hearing check or start pending) is when the menu may switch while
Eye is on; `EyeRun.startLocalEngine(restart:done:)` restarts with another local model and hands a failure back so the App
returns to the previous choice; `EyeRun.leaveLocal` stops the local engine and its screen memory when a cloud model takes
over. Public because the App's controller calls them. Tested in testEye (testEyeModelChoice).
`EyeCloudEvent` (2026-12-23, 7/9: `lines`, `end`) and the new `EyeRunHost.decideCloud` returning an
`AsyncStream<EyeCloudEvent>`: the App's call hands Claude's lines on while the model writes (EyeCloud.decideStreaming),
then its end (every answer, the error, or nil when cancelled). Public because the App makes the stream and the loop reads
it. The loop's internal `EyeCloudCall` takes the first line as soon as it comes and runs it; the later ones join
`EyeGoalState.queue` as they come (the next line's 6/9 check waits for one while the call still writes). A screen that
changed beyond what a line expected drops the rest and `cancelCloud` stops the CLI; so does a new call. eye.jsonl gets
`ttfaMS` (the goal's first action after its request, also on the panel: "첫 행동 … ms") and `callTTFAMS` (a cloud call's
first action after the call began). testEyeStreaming checks the first action runs while the fake CLI still writes and that
a call stopped while it writes leaves no process.

### AIEye (`app/modules/AIEye/`: EyeController, EyePanel, EyeOverlay, EyeModelMenu, EyeRun, EyeLoop, EyeAct, EyeSettle, EyeBrain, EyeTurn, EyeHands, EyeHearing, EyeVoice, EyeScreen, EyeMarks, EyeIntent, EyeApps, EyeWorkflow, EyeGoalState, EyeRecovery, EyeTiming, EyeToolText, EyeAnswerMap, EyeCloudCall, EyePrompt, EyeBench, EyeAppLink, EyeCheck, MacControl, MacElements, MacInput, MacMenus, MacWebAX, MacOCRClick), C4 (2026-12-26)
Eye's core and Mac control in one module (docs/THREE_PART_PLAN.md C4). Moved with `git mv` and no content change from
AIIntegrations (the Eye files, MacControl and MacElements, which use each other) and from AIRuntime (`EyeCheck`). Eye gets
its models only through AIRuntime's `ModelHub` (`screenSession`, `stream`, `ask`, `pick`); it imports no AIWorkspace,
AIChat or AIProjects. Only App imports AIEye (ToolHub, Settings, RunConditionsApp,
main, ModelsEngines). AppDelegate supplies `EyeAppLink` at startup. The notes on each C4 name stay in the AIIntegrations
section above (Eye, Mac hands, Mac control as text) and in AIRuntime's (EyeCheck).

C5a (30/40, 2026-12-26) moves `LocalEyeBrain` and `EyeController` into AIEye. The public controller members serve these callers.

- Startup and the menu use `shared`, `link`, `installHotKey`, `busy`, `isOn`, `canTurnOn`, `turnOn` and `turnOff`.
- Settings observes `state` and binds the display, limit, hands rules, speed, sound, voice, listening, shortcut and instructions.
- Consent and the controller's menu extension moved together so the panel and the settings card share the same selection rules.
- `EyeRunHost` and `EyeRun.init(host:brain:)` are internal now that only the controller constructs the loop.
  `LocalEyeBrain` and `EyeConsent` stay internal. Covered by testEye, testEyeCloudCLI, testModelHubRun and testModelHubList.

C5b (31/40, 2026-12-26) moves the panel (`EyePanel`, `EyeWindow`), the overlay (`EyeOverlay`) and the model menu's
AppKit menu and settings card into AIEye; App keeps no `Eye*.swift`. Public names, each for one App caller:
- `EyeController.showPanel(focus:)` and `hidePanel()`: the menu item and Settings' Open Panel button. `EyePanel` stays
  internal because its AppKit delegate methods would have to be public with it.
- `EyeOverlay` (`shared`, `style`, `setStyle`, `clearAll`) and `EyeOverlayStyle` (`bgName`, `fgName`): Settings' overlay
  colours and Clear All.
- `EyeModelCard(eye:card:row:)`: Settings › Eye › Model. Eye fills it; App passes its `SettingsCard` and `SettingsRow` so the
  page keeps one look.
- `EyeModelRoleRow(eye:row:)` (A12, 34/40): the models window's Roles tab row for eye.step. Eye fills the title, its
  `choiceTitle`, the note and the same menu as the card (without Manage Models…, the window it opens); App passes its
  `LocalRow`. One view instead of opening `menuRows`/`picked`/`choiceTitle`/`canSwitch`: picking goes through
  `setChoice` (consent, engine switch and undo), so the window and Settings save the one `ModelHub.choice(.eyeStep)` the
  same way.
Closed again: `EyeAppLink.eyePanel`/`.eyeOverlay`, `EyePanelLink` and `EyeRunOverlay` (the controller and the loop use the
module's own panel and overlay, still none without a link), `EyeMenuRow` and the controller members only the panel and the
card read (choice, cloud step, voice, docking, status, turns, submit, stop, install, pull). Same tests as C5a.

C4 public names: the same ones AIIntegrations and AIRuntime opened before (`docs/api/AIEye.txt` = the lines removed from
`docs/api/AIIntegrations.txt` and `EyeCheck` from `docs/api/AIRuntime.txt`); no new public name. One changed signature:
`EyeCheck.run` takes a `RunCancellation?` (the same type, AIRuntime's typealias) and fails with AIModels' `ScreenFailure`
instead of `EyeEngine.Failure`, because the check now runs on `ModelHub.screenSession(eye:<repo>)` instead of calling
`EyeEngine` (isOn, start, profile, keyframe, checkpoint, decide, stop); its scoring reads `ScreenAnswer`. The App's models
window reads only `message` of the failure, as before.

Eye actions and results (v3): EyeIntent.answer lets the existing intent reader return local arithmetic and time.
EyeOutcome.unverified, partial and waitingForUser let clients distinguish missing evidence, partial progress
and a user handoff from a successful goal. The App bundles eye_keymap.json for the Eye module only.

Eye rules and lanes (v3, F3-F5/F8): EyeIntent.siteSearch, toggle and again let the App's tests and panel read a site's
own search, a switch of the Mac (Wi-Fi) and "once more" as rules. EyeHands.Action.setting and media are the Mac's own
switch and media keys (no window to pin; their perform reads Wi-Fi back). EyeBrain.score is the multiple choice the
router's local lane asks the Mac's model (a default says unsupported, so other brains need nothing).

Eye step measurements (v3): `ModelHub.screenCall` keeps file lifetime, CLI event timing and ephemeral
request checks in AIRuntime. AIEye needs the launch, first text, result and exit offsets for its own log.
No account, permission or provider decisions move across the boundary.
Eye's cloud caller (v3, B2): `ScreenCloudCall` (`warm`, `send`, `cancel`, `ref`) and `ModelHub.screenCaller(_:run:)` let
Eye keep one caller per picked model so a provider that can start its next process ahead (Claude's spare, B3) does so
inside AIRuntime. Eye never names a provider (G8). Every other model's caller is `screenCall` as before.
Claude screen calls return at the first stream-json result. The exit callback can follow the return while AIRuntime
drains the pipes and reaps the process. A spare waits up to ten minutes for one message. Its launch must match the
current account environment, working directory, wrapper and arguments.

EyeRun split (2026-12-25, Eye plan v2 P1-P3, no behavior change, no public name): `EyeRun.swift` keeps turns, start and
stop and the stored state; `EyeLoop.swift` the goal loop (`EyeRun.Goal` per goal, `EyeRun.Look` per look, `loop`,
`ruleStep`, `decide`), the local model's feed and vision; `EyeAct.swift` the answer to an action (`answered`) and running
it (`act`: relocate, guardAction and card, perform, verifyStep, a bundle's second half, recovery); `EyeSettle.swift` the
user's input watch, settling and waiting for an opened app, early clauses and speculation. The members they share went
from `private` to internal; `turns`, `status`, `lastVisibleLabels` and `scope` are `public internal(set)` (read as before).
Hands and eyes, first batch (same day, H1 H2 H4 H5 H7 V1 V2 V6, all internal): `MacInput` (typing checked by
AXSelectedText/AXValue), `MacMenus` (the front app's menu bar as a short list), `MacWebAX` (Chrome/Electron accessibility on,
restored on finish; a per-app list cache), `MacOCRClick` (a label read on the working window when Accessibility has none).
Each is a `MacControl.Session` switch that is off by default and that only `EyeHands.begin` turns on, so the chat's `mac_*`
tools behave as before. A named rule click neither finds goes to the model as before (`EyeRun.handToModel`). Tested in
testMacHands, testMacElements, testEye.

| Promise | Users | Module test (`eye_contract.swift`) | User tests |
|---|---|---|---|
| Mac control: tools only for an account whose screen, input or apps rule allows them (a model on this Mac only Illuminati or Eye's hands); every hand action goes through the per-app card, the always-ask list and Esc; the bridge waits longer only for hands, `mac_wait` and `mac_run`. | App (ToolHub, RunConditionsApp, Settings) | no tools without an account or for an Ollama entry; slow names and waits | testMacHands, testMacHandsReview, testMacElements (mac_hands.swift, mac_elements.swift), testToolHub, testRunConditions |
| Eye: a spoken or typed request is split into clauses, rule clauses run by rule and the rest goes to the step model; the loop, marks, recovery and cloud calls behave as before the move. Esc twice within a second stops. | App (main, Settings) | clause split and rule/model choice; Esc guard | testEye, testEyeCloudCLI, testEyeRecovery, testEyeIntent, testEyeToolText (eye.swift, eye_intent.swift) |
| The models window's Eye check runs an Eye model through `ModelHub.screenSession` on the fixed screen of `mlx_eye/check.json` (Eye must be off) and marks it verified at 4 of 5 hits. | App (ModelsEngines) | the fixture is in the app's resources | testModelSources |

### AIRemote (`app/modules/AIRemote/`: AIRemote, RemotePage, RemotePush), 2026-11-17
The iPhone page (Settings → Chat → Connect iPhone, `app/macos/PhoneAccess.swift`): a small HTTP/1.1 server on 127.0.0.1 only
(`tailscale serve` brings `https://<mac>.ts.net/` to it) and the one page it serves. It knows no chat: the App's `PhoneServer.handle`
answers each `/api/` call from AIChat's `RemoteChats` (`RemoteChats.swift`) and
`ProjectCenter.decide`. Every `/api/` call needs the QR's key (header `X-Remote-Key` or `k`): any program on this Mac, the AI CLIs
included, reaches 127.0.0.1 and must not send messages or allow its own approvals. Depends on `AILocalization` only; used only by App.
| Promise | Users (files) | Module test | User tests (mode2.swift unless named) |
|---|---|---|---|
| A request is read only whole (head, then Content-Length bytes); chunked, broken or over `maxBody` is refused | PhoneAccess.swift | remote contract | testPhoneServer |
| `/api/` without the key (or with part of it) is 401; the page and icon need none; nothing else is served | PhoneAccess.swift | remote contract | testPhoneServer |
| The handler runs on the main queue (the chats are main-thread state) | PhoneAccess.swift | remote contract | testPhoneServer |
| A connection closes only when nothing moves for `idle` (60 s) or after `total` (15 min), so a slow but moving picture is not cut; answers go in 64 KB pieces; an `/api/` picture may be kept by the phone and `?w=` gives a small JPEG (PNG when it uses transparency) | PhoneAccess.swift | remote contract | testPhoneServer |
| Web Push (RemotePush): RFC 8291 aes128gcm (Appendix A), VAPID for the endpoint's origin, public https endpoints only, 404/410 removes; `manifest.json`/`sw.js` without the key and holding none, `/api/push/*` after it inside the module | PhoneAccess.swift | web push check (run_mode2 stage 12) | testWebPush |

Public, each with its reason: `RemoteServer` (init, `start`, `stop`, `running`, `port`: the App starts it with its key and handler),
`RemoteRequest`/`RemoteResponse` (what the handler reads and returns; `json`, `error`), `RemoteHTTP` (`parse`, `authorized`, `newKey`,
`maxBody`: the contract checks them, the App makes the key), `RemotePage.html()` (the App hands it to the server),
`RemoteServer.init`'s `idle`/`total` (2026-12-14: the contract checks the idle close with a short one; the App keeps the defaults),
`RemotePush` (`init(folder:)`, `Device`, `devices`, `changed`, `send`, `sendTest`, `setOn`, `remove`, `removeAll`: the App keeps one
in its own folder, decides what to send from the Inbox, and lists the devices in its iPhone window; the server serves its page part,
`manifest.json`, `sw.js` and `/api/push/*`), and `RemoteServer.init`'s `push`.
2026-12-27: the page's 권한 screen (`#perm`, docs/PHONE_PERMISSIONS.md): the App's `PhonePermissions` answers `/api/perm` (snapshot,
one change, `/pair`, `/unpair`); changing needs the paired phone's `x-perm-key` (its SHA-256 in the Keychain, never in `remote.json`),
and the page's key moved from the settings to the Keychain. No new public name here.
2026-12-15: `RemoteChats.drawCheck(_:text:room:)` (`POST /api/draw/check`): the page's `/draw` panel asks the Mac's own parser what
a typed line would draw or why not, so the phone needs no copy of it; `chat` and the composer's lists add "draw" (the option
table) while this Mac has a picture model, and each picture drawn here its "made" line and copy text.
AIChat's new public names for it (`RemoteChats.swift`, an enum, not an `extension Discussion`): `RemoteChats.list` (the sidebar's
sections as JSON values, built from the sidebar's own internal lists), `chat(_:_:opened:)` (one chat's messages, answers so far and
approval cards; opened counts as seen), `image(_:_:id:)` (a picture of that chat only) and `send(_:room:text:photos:)` (the message
box's path for any chat: queue while answering, TODO, or a new turn; photos imported like `addImage`), `search(_:_:)` (the
sidebar's ChatSearch for the page's search field) and `create(_:project:text:photos:)` (the page's new chat: a loose or project chat
made only with its first message, sent through `send`, removed again when that fails; the Mac's open chat stays) and
`inbox(_:now:)` (the inbox panel's pending approvals, TODO decisions and reviews, and explicit AI requests for the top of the page's list,
from `Inbox.make`, with the chat each opens and the approval detail and id for Allow/Deny on `POST /api/approval`) and
`decideKnowledge(_:apply:)` (2026-11-28, 회의 3/3: the same `POST /api/approval` for a knowledge review's change waiting in the
inbox, which `inbox` lists with its diff as the detail and Apply/Reject labels; nil when the id is not one, so PhoneAccess falls
back to "already decided") and
`composer(_:project:)` (2026-11-26: a new chat's message-box lists for `GET /api/chat/new`, the @ accounts and "/" ways that `chat`
also returns; `send` and `create` take the accounts picked from the @ list as `mentions`, which `prepare` checks like the Mac's) and
`fold(_:folded:)` (2026-11-26: `POST /api/fold`, the page's section and folder folds kept in the Mac's `SidebarFold`, which `list`
reports as "fold"/"folded", so a browser losing its storage, or another browser of the same Mac, no longer opens everything) and
`saveNotes(_:room:text:)` (2026-11-26: `POST /api/chat/<id>/notes`, the chat's 메모 edited on the page, into `ChatNotes`' open panel
when it shows that chat, else its file; `chat` returns them as "notes") and `projectInfo(_:project:)` (2026-11-26:
`GET /api/project?id=`, a project folder's Project info as JSON only to read: repository, rules file names (not their text), folders and files, links,
how many memory notes are in use per kind, chat-only folders, lock and the TODOs left; nothing on the page changes a project) and
`dismissRequest(_:room:)`/`restoreRequest(_:room:)` (2026-12-02: `POST /api/inbox/<room>/dismiss` and `/restore`, the page's swipe on
an AI's request and its Undo, the Mac panel's ✓ and Undo through `Discussion.dismissInputRequest`: only a chat's request, which `inbox`
marks "dismiss"; approvals and TODO items have no such way out) and `configure(_:room:_:)` (2026-12-02: `POST /api/chat/<id>/configure`,
the message box's account, model and thinking chips picked on the page and saved in the chat as the Mac's chips save them, checked
again: an account the chat may call, a model of the one account answering alone, a level its model takes, not while it answers;
`chat` returns the chips as "config", `composer` takes the new chat's picks as `account`/`model`/`effort` and `create` its `config`).
`inboxAction(_:id:do:text:)` (2026-12-05: `POST /api/inbox/<id>/<do>`, every inbox item's button from the page with the Mac panel's own
calls: Dismiss and Undo of a request, Ask again for a timed-out approval, Continue/Discard for a stopped split, Try again for a failed
answer, a TODO's answer, Your call, Done, Request changes, Stop and Done without answering; `inbox` lists each item's "actions") and
`decide(_:id:allow:scope:always:split:)` (2026-12-05: `POST /api/approval/<id>`, a card's Allow buttons from the page including Always
Allow for an outside tool and Allow during this split for a sub-room's command) and `rename(_:room:title:)`, `pin(_:room:pinned:)`,
`delete(_:room:)` (2026-12-06: `POST /api/chat/<id>/rename`, `/pin`, `/delete`, a chat row's swipe on the page, the Mac's right-click
Rename, Pin and Delete without a window on the Mac: the page asks before deleting; a chat answering, or with a job running, is refused).
`stop(_:room:)` and `sendQueued(_:room:)` (2026-12-16: `POST /api/chat/<id>/stop` and `/flush`, the message box's Stop and "Send now"
for any chat of this Mac, through the run's own token like the Mac's buttons; a chat that already finished is no error; `chat` returns
"stopping" and "queued"). `InboxLogin` and `InboxOutside` (`shared`, `logins`,
`signIn`; 2026-12-05): an outside MCP server that stopped for its sign-in lives in AIIntegrations, which AIChat may not import, so the
App hands the servers to the inbox and its Sign In button back. `InboxLogin.account` and `InboxOutside.accounts`, `signInAccount`,
`dismissAccount` (2026-12-11): the same for an AI account whose login expired (the usage readings and the login live in the App).
`InboxLogin.note` and `InboxOutside.dismissNote` (2026-12-13): a server another app put into mcp.json that waits to be turned on, with
what to do and a Remove button; the list lives in AIIntegrations, so the App hands it over and takes the dismissal back. `InboxWatch` (`shared`, `Item` and its fields, `appeared`, `start`, `stop`, `ids`; 2026-12-05):
the iPhone notifications follow new inbox items, which only AIChat can work out, and are sent by AIRemote, which only the App may
use: the App starts it while a phone is subscribed and sends what it reports.

## Records

Step records, falsification tables and dated measurements (A, M, T4, the direct AIChatRecords import, the earlier
steps): `docs/modules-history.md`, section "Moved from docs/MODULES.md (2026-11-15)" and before it.
