# AIChat split candidates: measured (plan step G, 2026-12-22)

Can one of the three bundles that `app-scaling-strategy.md` names become its own module without making AIChat's
internals public in bulk (AGENTS.md "Module rules")? Measured like T3 (`docs/modules-followup.md` "T3"): nothing was
moved or split. HEAD `f8dd1e1`. **Result: all three NO-GO**; the smaller cuts tried below are NO-GO too.

## Size
AIChat 29,485 of 78,557 module lines (`app/modules/*/*.swift`) = 37.5 %; the App (`app/macos`) adds 22,080.
S3 now holds AIChat at its share (ceiling 37.6 %, `tools/size_limits.txt`), so it cannot keep growing while this stands.

## Method
- `swiftc -dump-ast` of all AIChat files against the built modules (`build_modules.sh`). Every `decl=`/`bind=`
  reference to an `AIChat.(file)` declaration gives (file that uses it, file that declares it, name). Only references
  across files count; a name declared in an `extension` counts for the file the extension is in.
- Type names written in signatures are not always AST references, so the top-level types of each side were also
  matched as words in the other side's code (comments and strings removed, `check_module_dependencies.code_only`).
- A "name" is one declaration: a type, a member, an enum case or an init each count once, however often used.
  "public" = listed in `docs/api/AIChat.txt`; everything else is internal.
- Limits: a regex over the dump, not an index store. Implicit uses the AST does not print (some protocol witnesses)
  are missed; generic word matches may add a few. The verdicts below do not depend on the exact numbers: each has a
  structural blocker (a cycle or `extension Discussion`).

A bundle can sit in two places, and each needs one direction to be empty:
- **below AIChat** (AIChat imports it): the bundle may use no AIChat name at all (a cycle otherwise); every internal
  name AIChat uses from it becomes public.
- **above AIChat** (it imports AIChat, the App imports it): the rest of AIChat may not use it; every internal AIChat
  name it uses becomes public.

## Numbers
| Bundle | Lines | Bundle uses from rest of AIChat (internal / public) | Rest uses from bundle (internal / public) | Extensions across | Verdict |
|---|---:|---:|---:|---|---|
| Knowledge/Memory/Skills | 5,480 | 46 / 56 | 58 / 13 | none | **NO-GO** |
| Collaboration runs | 2,621 | 101 / 99 | 94 / 4 | 8 in the bundle (7 × `extension Discussion`, 1 × `SubRoomLink`) | **NO-GO** |
| Sync | 2,124 | 235 / 129 | 77 / 20 | `DeviceSync`: `extension Discussion`; rest: `KnowledgeMerge` extends `KnowledgeSync` | **NO-GO** |
| (Collaboration + `Discussion` + `Peer`) | 5,950 | 143 / 155 | 264 / 22 | 15 rest files `extension Discussion` | NO-GO (for comparison) |

Files and lines: Knowledge/Memory/Skills = KnowledgeApproval 281, KnowledgeCandidates 262, KnowledgeMerge 963,
KnowledgeReview 1,189, KnowledgeSync 606, Memory 1,154, Skills 590, ProjectMemoryCleanup 229, ProjectMemoryLink 206.
Collaboration = Debate 417, Meeting 492, Vote 194, Delegate 721, Collaboration 254, AgentRooms 134, SubRoomViews 409.
Sync = DeviceSync 642, SyncSnapshot 38, RemoteChats 838, KnowledgeSync 606 (also in the first bundle).

### Knowledge/Memory/Skills: NO-GO
- Below AIChat is a cycle: KnowledgeReview (46 names) and ProjectMemoryCleanup (47) run hidden meetings through
  Discussion (`openMeeting`, `prepareMeeting`, `meetingTeam`, `runDebate`, `removeMeetings` …); Memory, Skills and
  ProjectMemoryLink read chats (`ChatLink.shared.conversations`, `Conversation`, `ChatTurn`, `Enterprise.permits`) and
  ChatSearch's word matching (`bigrams`, `coverage`, `words`); KnowledgeMerge/Sync need `DeviceSync` and `UsageShare`.
  Names it uses come from ChatRecords.swift 20, DeviceSync 13, UsageShare 11, Discussion 10, Meeting 8, SidebarProjects 7.
- Above AIChat is a cycle the other way: ChatWindow (22 names), Inbox (19), Solo (14) and RemoteChats (13) use the
  stores (`MemoryStore`, `SkillLink`, `KnowledgeInbox`, `KnowledgeCandidates`, `ProjectMemory` …).
- Either way 58–102 names would be opened or cut. The App already uses its public face (`MemoryStore`, `SkillStore`,
  `KnowledgeReview*`, `MemoryLink`, `SkillLink`, `ProjectMemoryCleanupLink`).

### Collaboration runs: NO-GO
- Every file is an `extension Discussion` (debate, meeting, vote, delegate, collaboration, agent rooms, sub-room views):
  the runs are Discussion methods over its state (`activeMeeting`, `running`, `splitPlans`, `change(_:save:_:)` …, 53
  names from Discussion.swift, 79 from ChatRecords.swift). Moving them out is logic in an extension of another module's
  type (forbidden), and Discussion, ProjectChat (24), ChatWindow (15), RemoteChats (14) and Inbox (13) call 94 internal
  names back (`runDebate`, `holdMeeting`, `SplitStore`, `HeldMeeting`, `SubRoomCards` …).
- With Discussion and Peer inside the bundle the picture inverts: 264 internal names used by the rest (ChatWindow 121,
  ProjectChat 81) and 15 other files that extend Discussion. Discussion is the module's centre, not a part.

### Sync: NO-GO
- RemoteChats is a screen over the rest (244 names: Discussion, Inbox, SidebarFold, ChatNotes, Pictures …), DeviceSync
  extends Discussion (`continueRemote`, `saveState`, `openRemote`), and KnowledgeSync uses KnowledgeMerge/Memory/Skill
  stores (85 names) while KnowledgeMerge extends KnowledgeSync and uses 55 names of this bundle. ChatWindow uses 30.

## Smaller cuts tried
- Largest subset of each bundle that uses no other AIChat name (could sit below AIChat): **empty** for all three.
- KnowledgeApproval + KnowledgeCandidates (543 lines, the leaf of the first bundle): still use Memory/Skill/Review
  stores (55 names), and the rest would need 61 internal names public. NO-GO.
- Store core (KnowledgeApproval, KnowledgeCandidates, Memory, Skills, KnowledgeMerge; 3,250 lines): uses 145 outside
  names; the rest would need 129 internal names public. NO-GO.
- SyncSnapshot (38 lines): uses only `ChatTurn` (AIChat), already public; too small to be a module, and it cannot sit
  below AIChat while `ChatTurn` is there.

## What would change the verdict (each its own plan, none started)
1. Knowledge: a meeting-runner protocol AIChat injects (KnowledgeReview and ProjectMemoryCleanup stop naming
   Discussion), chat reads passed in as values, ChatSearch's word matching moved to the module that owns search, and
   the ChatWindow/Inbox/Solo uses narrowed to a small store API with a reason per public name (not ~60). Then measure
   the store core again.
2. Collaboration: only after Discussion's run state is a value the runs receive instead of `self`; that is a rewrite of
   the chat run core, not a split.
3. Sync: DeviceSync's `extension Discussion` moved into Discussion's side behind closures (T3 showed `start` can be
   injected), RemoteChats kept in AIChat as a screen; KnowledgeSync goes with the knowledge bundle if 1 ever holds.

Until then: split files inside AIChat (ChatWindow.swift 4,963 lines first: views, state and actions; Discussion.swift
2,439), and put new work in the module that owns it; S3's ceilings stop both files and AIChat's share from growing.
