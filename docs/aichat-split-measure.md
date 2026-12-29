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
