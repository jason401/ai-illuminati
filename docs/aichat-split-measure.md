# AIChat split candidates: measured (plan step G, 2026-12-22)

Can one of the three bundles that `app-scaling-strategy.md` names become its own module without making AIChat's
internals public in bulk (AGENTS.md "Module rules")? Measured like T3 (`docs/modules-followup.md` "T3"): nothing was
moved or split. HEAD `f8dd1e1`. **Result: all three NO-GO**; the smaller cuts tried below are NO-GO too.

## Size
AIChat 29,485 of 78,557 module lines (`app/modules/*/*.swift`) = 37.5 %; the App (`app/macos`) adds 22,080.
(2026-12-22 S3 held AIChat at its share; the module share cap was removed 2026-12-27 and the file cap 2026-12-29: no size limit now.)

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

Knowledge measured again after E5b (MeetingRunner): "재측정 (E6, HEAD 2d9f66be)" below. Still **NO-GO**.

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

## 재측정 (E6, HEAD 2d9f66be)
`docs/AICHAT_INTERNAL_PLAN.md` 8절(E6a 측정, E6b 판정)이다. E5b(`MeetingRunner`, 2d9f66be)와 E5a(`ChatRun`, a442b6df) 뒤에 Knowledge
묶음만 다시 쟀다. 코드는 바꾸지 않았다. **결론: NO-GO** (K1·K2·K4·K5·K6 실패, K3만 통과). 모듈을 만들지 않고 파일은 AIChat에 그대로 둔다.

```
python3 tools/probes/aichat_split_measure.py --bundle knowledge                    # 표의 "핵심"·"입구 포함" 줄
python3 tools/probes/aichat_split_measure.py --bundle knowledge --with UsageShare  # "+ UsageShare" 줄
```
`--modules DIR`로 `build_modules.sh` 결과를 다시 쓸 수 있다. 없으면 임시 폴더에 빌드한다(저장소·실제 데이터 안 건드림). 같은 HEAD에서 두 번
돌린 출력이 같았다(정렬, 시간 없음).

### 방법
- 위 "Method"와 같은 AST 방법이다. `three_part_measure.py`의 함수(`dump`, `named`, `Refs`, `block`, `TOP_TYPE`, `code_only`)를 import한다.
  그 파일의 `KEEP`(AIChat 안 참조를 버림)은 이 probe의 실행 안에서만 `{AIChat, main}`으로 바꾼다. `three_part_measure.py`는 고치지 않았다.
  AIChat과 App(`app/macos`)의 `-dump-ast`만 읽는다(AIChat 이름 참조 21,029개).
- 이름 하나 = 선언 하나(타입·멤버·enum case·init 각각 1). public = `docs/api/AIChat.txt`에 있음. internal 칸에는 AST에 안 나오고 단어로만
  찾은 internal 최상위 타입 수를 더한다(멤버가 public이 되면 그 타입도 public이어야 하므로).
- 한계: 위 "Limits"와 같다(정규식, 일부 암시적 사용 누락). 선언 위치가 없는 참조 468개 중 묶음 타입 이름 111개는 모두 컴파일러가 만든
  Codable/RawRepresentable 멤버(`CodingKeys`, `rawValue`, `allCases`)이고 같은 파일 안에서만 쓰여 경계 수에 영향이 없다. 판정은 경계값이
  아니어서(K2 96 대 30 등) rg로 다시 세지 않았다.

### 묶음 경계 (타입 목록)
9개 파일 5,465줄(KnowledgeReview 1,181, ProjectMemoryCleanup 222: E5b가 줄임) = 입구 502 + 핵심 4,963. UsageShare 96줄은 따로.
- **입구 (AIChat 쪽, Discussion을 받음)**: `KnowledgeReviewLink`(KnowledgeReview.swift 893–1181), `ProjectMemoryCleanupLink`(ProjectMemoryCleanup.swift
  10–222, 파일 전체).
- **핵심**: KnowledgeApproval: `KnowledgeProposal`, `KnowledgeDiffLine`, `KnowledgeApproval`, `ProjectMemoryKindApproval`, `KnowledgeInbox` ·
  KnowledgeCandidates: `KnowledgeCandidate`, `KnowledgeCandidates` · KnowledgeMerge: `KnowledgeCursor`, `KnowledgeDevice`, `KnowledgeRemote`,
  `KnowledgeFile`, `Merger`, `extension KnowledgeSync` · KnowledgeReview: `KnowledgeDecision`, `KnowledgeReviewRecord`, `KnowledgeReview` ·
  KnowledgeSync: `KnowledgeChange`, `KnowledgeState`, `KnowledgeHost`, `KnowledgeSync` · Memory: `MemoryScope`, `MemoryItem`, `MemoryChange`,
  `MemoryData`, `LockedMemory`, `MemoryStore`, `MemoryLink` · Skills: `SkillStore`, `RequestParts`, `SkillLink` · ProjectMemoryLink: `ProjectMemory`.
- **같이 가는 후보**: UsageShare: `UsageSummary`, `SharedUse`, `UsageShare`.

### 숫자
(a) 묶음 → AIChat 나머지, (b) AIChat 나머지 + App → 묶음(새 public = `docs/api/AIChat.txt`에 없는 이름), (c) 경계를 넘는 `extension`,
(d) 묶음 코드(주석·문자열 제외)의 단어 `Discussion`, (e) 묶음이 AIChat을 import해야 하나, 채팅 필드 = 묶음이 쓰는 `Conversation`·`ChatTurn` 멤버 수.

| 줄 | 줄 수 | (a) internal (AST + 단어) / public | (b) 새 public (AST + 단어) / 이미 public | (c) | (d) | (e) AIChat 필요 | 채팅 필드 |
|---|---:|---:|---:|---:|---:|---|---:|
| 이전 (f8dd1e1, 9개 파일 전체) | 5,480 | 46 / 56 | 58 / 13 | 0 | – | 예 | – |
| **핵심** | 4,963 | **26** (23 + 3) / 27 | **96** (89 + 7) / 65 | 0 | **1** | **예** | 11 |
| 핵심 + UsageShare | 5,059 | **14** (13 + 1) / 27 | **98** (90 + 8) / 65 | 0 | 1 | 예 | 11 |
| 입구 포함 | 5,465 | 40 (36 + 4) / 49 | 58 (51 + 7) / 63 | 0 | 11 | 예 | 18 |
| 입구 포함 + UsageShare | 5,561 | 28 (26 + 2) / 49 | 58 (51 + 7) / 63 | 0 | 11 | 예 | 18 |

- 이전 줄과 비교할 것은 "입구 포함"이다: (a) internal 46 → 40, (b) internal 58 → 58. (b) public 13 → 63은 이번에 App의 사용(`MemoryStore`,
  `SkillStore`, `KnowledgeReview*` …)을 넣었기 때문으로 본다. 이전 측정 스크립트가 남아 있지 않아 셈 방식이 같은지는 확인 못 했다.
- (a) 핵심, 26개의 출처(선언 파일): UsageShare 10(`UsageShare.combined/due/entries/fileName/uses`, `UsageSummary.at/skills/init/Use.lastUsed`,
  `SharedUse.chats`) + 단어 `UsageShare`·`UsageSummary`, ChatSearch 4(`bigrams`, `coverage`, `normalized`, `words`) + 단어 `ChatSearch`,
  DeviceSync 4(`decoder()`, `encoder()`, `interval`, `download`), KnowledgeReview 입구 3(`KnowledgeReviewLink.eligible/sharedUsage/takesSynced`),
  ChatTools 1(`ChatLink.projectMemoryLock`), ChatApp 1(`toolFailure`). 쓰는 파일: KnowledgeSync 13, KnowledgeReview 7, Memory 6,
  ProjectMemoryLink 4, Skills 4, KnowledgeMerge 3.
- (a) 핵심이 쓰는 public 27개도 AIChat 이름이라 사이클이다: `Conversation`·`ChatTurn`과 멤버 13, DeviceSync 8(`DeviceSync`, `shared`, `deviceID`,
  `deviceName`, `folder`, `folderAvailable`, `settings`, `DeviceSyncSettings.syncsKnowledge`), `ChatLink.shared/conversations/day` 3,
  `Enterprise.permits(_:lock:)`, `SidebarProjects.key`, `KnowledgeReviewLink.isReviewHost`.
- UsageShare: 묶음 밖에서 쓰는 것은 `DeviceSync.interval` 하나, 묶음 밖 사용자는 입구 한 곳(`UsageSummary.init` ← KnowledgeReviewLink)뿐이다.
  같이 옮기는 것이 맞다(핵심 (a) 26 → 14, (b) +2).
- (b) 핵심, 96개를 쓰는 파일: KnowledgeReview 입구 39, Inbox 19, RemoteChats 13, ChatTurnLines 12, Solo 11, ProjectMemoryCleanup 입구 5,
  Enterprise 3, ProjectChat 3, DeviceSync 2, ChatSidebar 1, ChatTurnView 1, App Settings 1(`MemoryItem.init`). 선언 파일: KnowledgeReview 24,
  KnowledgeApproval 20, Memory 17, KnowledgeCandidates 14, ProjectMemoryLink 8, Skills 4, KnowledgeSync 2. 입구만 쓰는 이름이 39개
  (`KnowledgeReview.apply/material/classifyBatch/conflicts/decisions/unusedSkills/readyTrials/recordAttempt/holdTainted/cooldown …`,
  `KnowledgeCandidate.*`)이고, 입구를 빼도 57개다.
- (c) 0: 경계를 넘는 extension이 없다(KnowledgeMerge의 `extension KnowledgeSync`는 핵심 안끼리).
- (d) 핵심 1: `KnowledgeSync.start(discussion:)`(KnowledgeSync.swift 132행). 입구 10: KnowledgeReview 8, ProjectMemoryCleanup 2(E5b 전 2f76455c에서는
  15, 5). 회의 호출은 모두 입구 안의 `MeetingRunner`(이름 10개: `open`, `hold`, `finish`, `team`, `meets`, `autoPicked`, `label`, `projectBrief`,
  `room`, `token`)이고 핵심에는 0이다.
- (e) 핵심이 쓰는 모듈: AIAccounts, AILocalization, AIProjects, AIWorkspace(+ Foundation, Combine, CryptoKit, Darwin, Security). AIRuntime·AIChatRecords는
  입구만 쓴다(KnowledgeReview.swift의 `import AIRuntime`은 입구 몫). 그리고 AIChat.
- 채팅 필드 11(핵심): `Conversation.id`, `title`, `turns`, `workspace`(WorkspaceBinding, AIWorkspace), `enterpriseLock`(EnterpriseLock, AIAccounts),
  `meetingOf`, `agentOf`(Skills가 nil인지만 봄: Bool 둘로 충분), `ChatTurn.id`, `question`, `answeredAt`, `mode`.

### 판정 (E6b)
| # | 기준 | 값 | 판정 |
|---|---|---|---|
| K1 | (a) internal 0, 아니면 이름마다 옮김/주입이 적혀 있고 주입 요구사항 합 ≤ 12 | 핵심 26(UsageShare를 같이 옮기면 14) + 사이클인 public 27. 아래 seam 초안의 주입 요구사항 12~18 | **실패** (경계라 큰 값 18, 12 초과 6) |
| K2 | (b) 새 public ≤ 30, 이름마다 이유 | 핵심 96(UsageShare 포함 98). 입구를 빼도 57 | **실패** (66 초과) |
| K3 | (c) = 0 | 0 | 통과 |
| K4 | 핵심의 (d) = 0, 회의는 `MeetingRunner`로만 | 1(`KnowledgeSync.start(discussion:)`). 핵심의 회의 호출 0 | **실패** (1) |
| K5 | (e)가 graph 안 모듈뿐(AIChat 없음), 채팅은 값 snapshot | AIChat 필요(채팅 13 + 그 밖 27). AIChat 이름을 빼면 4개 모듈 모두 graph 안. snapshot 필드 11 | **실패** |
| K6 | 계약 테스트 13개가 AIChat 없이 컴파일 | 0/13(핵심이 AIChat 이름을 씀). 테스트 본문도 11/13이 AIChat 타입을 씀 | **실패** |

K1 seam 초안(핵심 + UsageShare 기준, 남은 이름마다):
| 이름 | 처리 | 요구사항 |
|---|---|---|
| UsageShare 10 + 타입 2 | 같이 옮김 | 0 |
| DeviceSync internal 4 + public 8 | KnowledgeSync가 받는 sync 폴더 protocol: `deviceID`, `deviceName`, `folder`, `folderAvailable`, `syncsKnowledge`, 설정 바뀜 알림, `interval`, `download`. `encoder`/`decoder`는 같은 설정을 묶음에 복사 | 8 |
| `KnowledgeReviewLink.eligible/sharedUsage/takesSynced/isReviewHost` | 모두 `start(discussion:)` 안. `start`가 `shareable` closure를 받고, 세 대입은 AIChat 쪽 `DeviceSync.start`로(KnowledgeSync의 `isReviewHost`·`sharedUsage`가 public: K2 +2) | 1 |
| ChatSearch 4 + 타입 | 글자 맞춤 함수 주입(4). 또는 같이 옮김(0, 대신 AIChat ChatSearch가 묶음 이름 5개를 public으로 씀: K2 +5) | 0~4 |
| `ChatLink.shared/conversations/projectMemoryLock` | 채팅 snapshot을 주는 closure 1, 프로젝트 잠금 closure 1. `ChatLink.day`는 날짜 형식이라 복사 | 2 |
| `Enterprise.permits(_:lock:)` | closure | 1 |
| `SidebarProjects.key`, `toolFailure` | 순수 함수·한 줄이라 복사(또는 closure 1씩) | 0~2 |
| 합 | | **12~18** |

12는 ChatSearch를 같이 옮기고(K2 +5) helper 셋을 복사할 때만 나오는 경계값이라, 8절 "위험"대로 큰 값 18로 판정한다. 이 seam은 아직
코드에 없다(초안일 뿐).

### NO-GO: 바꿀 일 (각각 따로, 시작 안 함)
1. **K4 (작음)**: `KnowledgeSync.start(discussion:)` → `start(shareable: @escaping () -> Set<UUID>)`, `KnowledgeReviewLink.isReviewHost/takesSynced/
   sharedUsage` 대입 세 줄은 `DeviceSync.start`로. 핵심의 `Discussion` 0, K1 이름 4개 감소. 테스트 `testKnowledgeSyncReviewHost`, `testKnowledgeSyncMerge`.
2. **K1·K5**: 채팅 snapshot struct(필드 11, `Conversation`·`ChatTurn` 대신), DeviceSync 앞의 sync 폴더 protocol(8), ChatSearch의 글자 맞춤 함수를
   검색 주인 모듈로(K1 −4~5). 남은 이름 상위 파일: KnowledgeSync 13, KnowledgeReview 7, Memory 6.
3. **K2 (가장 큼)**: 입구만 쓰는 39개는 리뷰의 회의 밖 단계(후보 고르기·자료 만들기, 결과 적용)를 핵심 함수 두 개로 묶으면 약 5개로 준다.
   입구 밖 57개는 Inbox·RemoteChats(승인 목록: `KnowledgeApproval`, `KnowledgeDiffLine`, `KnowledgeInbox`, `ProjectMemoryKindApproval` 약 23개)를
   표시용 값 하나로, ChatTurnLines 12(한 턴의 지식 변경·되돌리기)와 Solo 11(답 규칙: `MemoryStore.rule/localFacts/saveRule`,
   `ProjectMemory.rule/toolRule/permits`, `SkillLink.rule`)을 작은 API로 줄여야 30 아래가 된다.
4. **K6**: 1·2 뒤에 따라온다(sync 폴더와 채팅 snapshot의 테스트용 가짜). 앱 경로 테스트 `testKnowledgeReview`, `testProjectMemoryCleanup`,
   `testProjectMemory*`는 AIChat 쪽에 남는다.

1은 혼자 해도 되는 작은 일이다. 2·3은 각각 별도 계획이 필요하고, 다 한 뒤 `aichat_split_measure.py --bundle knowledge --with UsageShare`로
다시 잰다. 그때까지 파일은 이미 `Knowledge*`·`Memory*`·`Skills`·`ProjectMemory*`·`UsageShare`로 모여 있으니 그대로 둔다.

## 라운드 3 빌드 시간 기준선 (2026-12-28, HEAD `c6d807d`)
AIChat 정리를 라운드 8(Discussion 상태 0)에서 멈출지, 라운드 10(AIChatCore 모듈 분리)까지 갈지 정할 근거다. 코드·가드·빌드
스크립트는 바꾸지 않았다. `git archive HEAD`를 `$TMPDIR/aichat-measure.*`에 풀고 그 복사본에서 쟀다(서명 없음, 실제 앱·데이터
안 건드림). 복사본은 끝나고 지웠다.

- Mac: MacBook Pro `Mac15,6`, Apple M3 Pro(성능 코어 5 + 효율 코어 6, `hw.ncpu` 11), 18 GB, macOS 27.3.1,
  Swift 6.4.4(CommandLineTools), SDK 27.3. 앱 몇 개(AI Illuminati, AI Face 등)가 켜져 있었고 load average는 4–11이었다.
- 모듈: `build_modules.sh`의 `build()`를 그대로 복사하고 `xcrun swiftc` 앞뒤에 시계만 단 스크립트로, 그래프 순서(의존 모듈 먼저)대로
  하나씩 컴파일했다. 시간은 swiftc 한 번의 wall clock이다.
- -O 경로(build_app.sh:50–53과 같은 옵션): 모듈 `-O -target arm64-apple-macos13.0`, 이어서 app
  `xcrun swiftc -swift-version 5 -O -target arm64-apple-macos13.0 -framework Cocoa … -I $MODULES -o … app/macos/*.swift $MODULES/lib*.a`.
  `-module-cache-path`는 build_app처럼 주지 않았다(기본 SDK 모듈 캐시, 이미 채워져 있음).
- 테스트 경로(run_mode2.sh:210/226과 같은 옵션): 모듈 `-j11 -enable-testing -module-cache-path $CACHE`(-O 없음, -target 없음).
  비교용 app 컴파일은 `-j11 -module-cache-path $CACHE`로 `app/macos/*.swift`만(실제 테스트의 [8] 컴파일은 tools/tests 파일이 더 붙는다).
- `-j`: AIChat만 위 -O 명령에 `-j11`을 더해, -O 1–3회차에서 만든 의존 모듈을 그대로 두고 다시 컴파일했다. app도 같은 식으로 `-j11`을 더해 쟀다.

### 확인한 것: 모듈별 시간 (초)
| 모듈 | -O (3회 중앙값) | -O 3회 | -O 없음, run_mode2 옵션, 캐시 있음 (1회) | 같은 옵션, 빈 SDK 모듈 캐시 (1회) |
|---|---:|---|---:|---:|
| AIAccounts | 1.76 | 1.76 / 1.72 / 1.76 | 0.37 | 19.56 |
| AILocalization | 0.31 | 0.31 / 0.33 / 0.31 | 0.19 | 0.19 |
| AIModels | 3.51 | 3.49 / 3.51 / 3.52 | 0.41 | 0.80 |
| AIRuntime | 58.31 | 57.87 / 58.39 / 58.31 | 4.16 | 5.92 |
| AIWorkspace | 10.38 | 10.37 / 10.38 / 10.76 | 0.84 | 8.05 |
| AIAssistant | 32.34 | 31.96 / 32.34 / 32.73 | 2.04 | 1.91 |
| AISpaces | 7.52 | 7.45 / 7.52 / 7.53 | 0.95 | 6.50 |
| AIProjects | 40.18 | 39.42 / 40.18 / 40.21 | 3.97 | 3.86 |
| AIChatRecords | 3.23 | 3.23 / 3.22 / 3.29 | 0.48 | 0.67 |
| **AIChat** | **142.36** | 141.16 / 142.36 / 143.58 | **15.25** | 12.78 |
| AIIntegrations | 37.13 | 36.57 / 37.13 / 37.38 | 2.18 | 4.53 |
| AIMacControl | 6.41 | 6.41 / 6.41 / 6.58 | 0.93 | 8.84 |
| AIRemote | 4.44 | 4.41 / 4.44 / 4.51 | 0.55 | 0.63 |
| 모듈 합계 | 348.08 | 344.55 / 348.08 / 350.66 | 32.48 | 74.40 |
| app (`app/macos/*.swift`) | 76.45 | 76.45 / 76.68 / 76.45 | 8.65 | 9.66 |
| 모듈 + app | **424.76** | 421.00 / 424.76 / 427.11 | 41.13 | 84.06 |

| `-j11` (-O 포함) | 3회 | 중앙값 | `-j` 없을 때 중앙값 |
|---|---|---:|---:|
| AIChat | 45.28 / 32.94 / 30.70 | **32.94** | 142.36 |
| app | 18.71 / 19.23 / 20.02 | **19.23** | 76.45 |

- "모듈 합계"는 측정 스크립트 전체의 wall clock이라(zsh 시작, `.see` 링크 포함) 모듈별 시간을 더한 값(344.41 / 347.93 / 350.47,
  32.32, 74.24)보다 0.1–0.2 s 크다. "모듈 + app"은 회차마다 모듈 합계 + app이다.
- -O 3회는 서로 2 % 안쪽이다. `-j11` AIChat 1회차 45 s는 나머지 둘(31–33 s)보다 느려서 중앙값을 쓴다.
- 빈 SDK 모듈 캐시 열의 AIAccounts 19.6 s, AIWorkspace·AISpaces·AIMacControl 6–9 s는 SDK 모듈(Foundation, WebKit,
  ScreenCaptureKit …)을 처음 만드는 시간이다. run_mode2는 `$CACHE`를 실행 사이에 두므로 보통은 "캐시 있음" 열이다.
- -O 없이 `-j11`인 테스트 경로에서 AIChat은 15 s, -O에 `-j` 없는 build_app에서는 142 s다. 앱 빌드에서는 -O와 동시 실행 작업 수가 대부분의 시간을 정한다.

### 확인한 것: ChatTurnView.swift 주석 한 줄을 바꾸면 다시 컴파일되는 것
- build_app.sh: 빌드마다 `mktemp -d`로 빈 폴더를 만들어 13개 모듈과 app을 모두 컴파일한다 → 위 표의 "모듈 + app" 전체(-O 424.8 s, 3회 중앙값).
- run_mode2.sh: 복사본에서 213행과 같은 키를 계산해 보니 주석 한 줄로 `bb9f830e3dda8db4` → `bafb6ed57e712775`로 바뀌었다(되돌리면
  원래 키). 새 키 폴더에 13개 모듈을 모두 다시 빌드한다 → 32.5 s(캐시 있음, 1회), 그 뒤 [8] 컴파일.

### 이론값: 한 줄 바꿨을 때 -O 빌드 시간 (초, 위 3회 중앙값으로 계산)
UI 몫은 **어림**이다: AIChat 72개 파일 중 `import SwiftUI`가 있는 파일 30개(41.7 %, ChatTurnView 포함)로 비례 배분했다. 줄 수로는
11,882 / 29,982줄(39.6 %)이라 UI 몫이 56.4 s, (iii)이 132.9 s가 된다. 파일마다 컴파일 비용이 같다는 가정이고, Core/UI 경계의
cross-module 비용(-O의 모듈 간 inlining이 없어지는 것, 늘어나는 public)은 넣지 않았다.

| 경우 | 다시 컴파일되는 것 | 계산 | 시간 | (i) 대비 | AIChat(또는 그 UI) 몫 |
|---|---|---|---:|---:|---:|
| (i) 지금 | 모듈 13개 전부 + app | 회차별 (모듈 + app)의 중앙값(중앙값끼리 더하면 424.5) | **424.8** | – | 142.4 s = **33.5 %** |
| (ii) 바뀐 모듈과 그 사용자만 다시 빌드하는 캐시 | AIChat + app | 142.36 + 76.45 | **218.8** | −206.0 | 65.1 % |
| (iii) (ii) + AIChat을 Core/UI로 나눔 (어림) | AIChat-UI + app | 0.417 × 142.36 + 76.45 | **135.8** | −289.0 | 43.7 % |
| 참고: (i) + AIChat만 `-j11` | 전부, AIChat `-j` | 424.76 − 142.36 + 32.94 | 315.3 | −109.4 | 10.4 % |
| 참고: (i) + AIChat·app `-j11` | 전부, 두 곳 `-j` | 315.3 − 76.45 + 19.23 | 258.1 | −166.6 | 12.8 % |
| 참고: (ii) + AIChat·app `-j11` | AIChat + app | 32.94 + 19.23 | 52.2 | −372.6 | 63.1 % |

- (ii) → (iii)로 Core/UI 분리가 더 줄이는 폭은 83.0 s(어림)이다. 같은 기준에서 (i) → (ii) 캐시만으로 206.0 s, (i)에서 AIChat만
  `-j11`로 109.4 s(app까지 166.6 s)가 줄어 둘 다 분리보다 크다. 나머지 모듈의 `-j`는 재지 않았다(더 줄 수 있음).
- Core 파일을 바꾸면 Core와 UI, app이 모두 다시 컴파일되므로 그때는 (ii)와 같다(분리 이득 없음).

### 결론
- 판단 기준(AIChat 몫이 그 빌드 시간의 절반 이상이면 라운드 10까지, 아니면 8까지 하고 10은 보류)을 적용하면: 지금 구조에서 한 줄
  바꿨을 때 빌드 시간은 전체 빌드 424.8 s이고 그중 AIChat은 142.4 s(**33.5 %**, -O 3회 중앙값)라 절반이 안 된다. 테스트 경로도
  모듈 32.5 s + 비교용 app 컴파일 8.7 s 중 15.3 s(37 %, 1회; 실제 [8] 테스트 컴파일은 재지 않음)다. → **라운드 8까지 하고 라운드 10은 보류.**
- 따로 적을 사실: 측정상 (ii) 모듈 캐시(−206 s)와 `-j11`(AIChat만 −109 s, app까지 −167 s)이 각각 줄이는 폭이 (iii) Core/UI 분리가
  더 줄이는 폭(−83 s, 어림)보다 크다. 분리는 캐시가 있어야 효과가 나고(캐시가 생기면 AIChat 몫이 65 %가 되어 기준을 넘는다), 캐시나
  `-j` 도입은 build_app.sh·build_modules.sh(가드) 변경이라 사용자 결정이 필요하다. 이 TODO에서는 하지 않았다.

## 사이드바 다시 그리기 (S1~S3b 전후, 2026-12-29, HEAD `27317ef`)
S1(옮기기 목록 1회), S2(hover 분리), S3a·S3b(사이드바가 SidebarFeed 요약만 관찰)로 답 스트리밍 중 사이드바가 덜 다시 그려지는지
`SidebarCount`(SidebarFeed.swift, `AI_ILLUMINATI_SIDEBAR_COUNT=1` 또는 DEBUG에서만 시간 재기·출력)로 셌다. 세 트리를 같은 하네스로 쟀다.
- **전**: `4e33ba6`(S1 바로 전). `git archive` 복사본($TMPDIR)에만 같은 카운터를 임시로 넣었다. SidebarFeed가 없어 요약 열은 –.
- **S3b**: `27317ef` + 카운터만.
- **S4**: S3b + `ChatSidebar`를 Equatable로(ChatView에서 `.equatable()`). 이 절과 같은 commit.

### 방법
- `zsh tools/tests/sidebar_redraws.sh`: 앱처럼 -O(+`-j`)로 빌드, 화면 밖 채팅 창(1040×720, 사이드바 고정)에 ChatView 전체를 띄운다.
  채팅 20개와 700개(각 turn 1개, 30번째마다 고정, 메모리에만), 크기마다 3회, 회마다 `mktemp -d` 테스트 홈. 시나리오마다 카운터를 0으로.
- 스트리밍: 열린 채팅에 turn 추가 + `runningRooms`에 넣기 → `changeWriting` 200번(25 ms 간격, 2초마다 저장) → 완료(final, 빼기).
  가짜 모델 = Solo가 조각마다 부르는 Discussion 쓰기 경로를 직접 부른 것이다(CLI·Solo 경로 자체는 안 거침).
- 타이핑: 입력창 NSTextView에 `insertText` 50번(20 ms 간격). 끝에 `draft` 50글자를 확인했다.
- hover: 행 20개를 차례로 나갔다 들어감(나감·들어옴 39번). 화면 밖의 키 창이 아닌 창에는 SwiftUI 포인터 이벤트가 가지 않아(mouseMoved,
  tracking area 직접 호출 모두 hover 0) 행의 `onHover`가 부르는 함수를 직접 불렀다: 전 `discussion.hover`, S3b·S4 `SidebarRowHover.set`.
- 센 것: ChatView body, ChatSidebar body, 목록(`sidebar()`)을 만드는 시간(행 view 자신의 body, 레이아웃, 그리기는 빠짐), 요약 계산 횟수·시간, state 변경.

### 확인한 것 (횟수는 3회 모두 같거나 범위, 시간은 3회 중앙값)
| 시나리오 | 채팅 | ChatView body 전 / S3b / S4 | **사이드바 body** 전 / S3b / S4 | 요약 계산 S3b / S4 (state 변경) | 목록 1회 ms 전 / S3b / S4 | 벽시계 s 전 / S3b / S4 |
|---|---:|---|---|---|---|---|
| 창 열기(1 s) | 20 | 5 / 5 / 5 | 4 / 4 / 4 | 1 / 1 (0) | 8.28 / 8.21 / 8.24 | 1.28 / 1.27 / 1.28 |
| 창 열기(1 s) | 700 | 5 / 5 / 5 | 4 / 4 / 4 | 1 / 1 (0) | 10.95 / 10.59 / 10.59 | 1.60 / 1.32 / 1.32 |
| 스트리밍 200조각 | 20 | 205 / 205 / 205 | 205 / 207 / **2** | 203–204 / 204 (2 / 2) | 0.21 / 0.19 / 0.62 | 5.83 / 5.80 / 5.80 |
| 스트리밍 200조각 | 700 | 209 / 205 / 205 | 209 / 207 / **2–3** | 202–204 / 202–204 (2 / 2–3) | 2.75 / 2.49 / 3.47 | 13.28 / 5.96 / 5.69 |
| 타이핑 50글자 | 20 | 51 / 51 / 51 | 51 / 51 / **0** | 51 / 50–51 (0) | 0.27 / 0.25 / – | 1.45 / 1.43 / 1.43 |
| 타이핑 50글자 | 700 | 51 / 51 / 51 | 51 / 51 / **0** | 50 / 51 (0) | 2.75 / 2.49 / – | 3.57 / 1.46 / 1.45 |
| hover 20줄 | 20 | 20 / 0 / 0 | 20 / **0** / 0 | – (0) | 0.42 / – / – | 1.34 / 1.34 / 1.34 |
| hover 20줄 | 700 | 20 / 0 / 0 | 20 / **0** / 0 | – (0) | 2.90 / – / – | 1.58 / 1.34 / 1.34 |

- 요약 1회 시간(S4에서 잼): 채팅 20개 0.07–0.09 ms, 700개 1.36–1.71 ms(-O). S3b는 같은 코드라 같다고 본다(재지 않음).
- 벽시계의 바닥은 하네스가 기다리는 시간이다: 스트리밍 5.55 s, 타이핑·hover 1.3 s. 700채팅 스트리밍은 전 +7.7 s(조각당 약 37 ms),
  S3b +0.41 s, S4 +0.14 s. 사이드바 말고 ChatView 등 창 전체의 시간이 함께 들어 있다.
- 창 열기 목록 시간은 첫 그리기(4번 중 1번이 대부분)라 세 트리가 같다.

### 해석
- S2로 hover는 사이드바 body 20 → 0(ChatView도 20 → 0)이 되었다. S3b만으로는 스트리밍 207·타이핑 51로 **기대(시작 1 + 답하는 AI + 완료 1~2)와 크게
  달랐다**. 요약은 2번만 바뀌었으므로(state 변경 2) 요약에 글 내용이 섞인 것은 아니고, 사이드바 body 수가 ChatView body 수를 따라갔다:
  ChatView가 Discussion이 바뀔 때마다 `ChatSidebar(...)`를 새로 만들고, SwiftUI가 그것을 이전 값과 같다고 보지 못해 body를 다시 돌렸다.
  비교하지 못하는 속성(`@StateObject` hoverOwner, `@AppStorage`)이 이유라고 **어림**한다(속성을 하나씩 빼 보지는 않았다).
- 수정(S4): `ChatSidebar: Equatable`(discussion·feed·model이 같은 객체면 같음) + ChatView에서 `.equatable()`. 사이드바는 자기가 관찰하는 것
  (feed, 공유 store들, AI 색 `@AppStorage`)이 바뀔 때는 그대로 스스로 다시 그린다. 스트리밍 2–3번 = 시작(답하는 AI·running) 1 + 완료 1,
  3번째는 2초마다 저장이 분 경계를 넘겨 `updatedMinute`가 바뀐 때로 본다(어림). 기대 범위 안이다.
- 700채팅 스트리밍 벽시계가 전 13.3 s → S3b 6.0 s로 준 것은 body 수가 아니라(같음) 전에는 행 view들(SidebarRow, ChildRoomRow 등)도
  Discussion을 직접 관찰해 함께 다시 그려졌기 때문으로 **어림**한다(따로 재지 않음).
- 남은 비용: 요약 계산은 Discussion이 바뀔 때마다(조각·글자마다) 1번이다. 700채팅에서 1회 1.4–1.7 ms, 200조각에 약 0.3 s의 메인 스레드.
  한 프레임(16.7 ms)보다 작아 체감은 작을 것으로 어림한다. 줄이려면 글 내용만 바뀐 변경에서 요약을 건너뛰는 방법이 있다(이번엔 안 함).
- 회귀 검사: `tools/tests/screens_idle.swift`(run_mode2 [11/12])가 답 시작·완료 때 사이드바가 다시 그려지고, 40조각 동안 ChatView ≥ 30번,
  사이드바 ≤ 5번인지 본다.
- 확인 못 한 것: 실제 CLI로 받는 답, 실제 마우스 hover, 설치한 앱에서의 체감(실기 확인 필요).
- 실기 확인 목록: 새 답 시작·완료·멈춤 때 사이드바 점·스피너, 안읽음 점, 제목 바뀜·고정·프로젝트 이동, 채팅 선택 강조, 사이드바 검색,
  줄 hover 배경과 … 버튼, 하위방·회의 줄 펼치기, 'n분 전' 툴팁, 긴 답 스트리밍 중 체감 버벅임(700채팅 정도의 목록에서).
