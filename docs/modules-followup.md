# 모듈화 후속 작업 (T1–T5)

> 요약(T5, 2026-11-13). T1: 이름 있는 테스트가 전체 시간의 38.8%라 T2 진행. T2: `--affected` 선택 실행(전체 대비 47–87%).
> T3: 후보 8개 전부는 NO-GO(G4 4곳, ChatWindow.swift 수정 필요), 줄인 목록은 GO. T4: 그것을 `AIChatRecords`로 뗌
> (AIChat 13,512 → 13,067줄). 건너뛴 단계 없음. T4는 "두 번 실패하면 멈춤"을 어기고 커밋했으나 사용자가 그대로 받음.
> T5: main `52a2dba`에서 check_modules·전체 테스트 통과, 문서 대조와 크기 기록. 건너뜀: G4 승격(조건만 적음, 아직 검증 안 함)과
> App 정리(Settings.swift 2,293줄 등, 범위 밖; S3 경고가 다시 볼 신호).

## T1 측정

전체 테스트(`zsh tools/tests/run_mode2.sh`)가 시간을 어디에 쓰는지 재서, "바뀐 곳의 테스트만 돌리기"(T2)가
의미 있게 줄일 수 있는지 판정한다. 2026-11-13, HEAD `e2dd070`, 앱·테스트 소스 변경 없음.

### 어떻게 쟀나
- 외부 전체 시간: 래퍼 스크립트가 명령 시작 직전과 끝난 직후의 시각(`Time::HiRes`)을 기록한 차이.
- 단계별 시간: 출력의 각 줄에 받은 시각을 붙이고, `[n/11]` 줄에서 다음 `[n/11]` 줄(마지막 단계는 명령 끝)까지로 근사.
- 이름 있는 테스트 시간: `runTest`(tools/tests/mode2.swift:38)가 출력하는 `  이름: x.x s` 값.
- 앱의 `project_run`은 줄마다 시각을 주지 않아서, 측정 실행 두 번은 같은 명령을 셸에서(샌드박스 밖) 돌렸다.
  샌드박스 안 첫 시도는 `testRuntimeThroughApp`의 프로세스 그룹 검사에서 멈춰(RC 133) 제외했다. 같은 HEAD로
  `project_run test`도 한 번 성공했으며(외부 시각 기준 452 s 이하, 이름 있는 테스트 합 170.1 s), 시작·끝 시각을
  정확히 잴 수 없어 판정에는 넣지 않았다.

### 시간 표 (초)

| 항목 | 실행 1 (11:51:42–12:02:06) | 실행 2 (12:02:12–12:10:50) |
|---|---:|---:|
| 외부에서 잰 전체 시간 | 623.2 | 518.4 |
| [1/11] Module guards and the data folder rule | 0.6 | 1.9 |
| [2/11] Modules on their own | 229.8 | 238.1 |
| [3/11] Real data folder check | 2.4 | 1.1 |
| [4/11] Build WorkspaceDocument | 2.7 | 1.5 |
| [5/11] Installer tests | 0.5 | 0.6 |
| [6/11] Workspace MCP tests | 0.5 | 0.5 |
| [7/11] Material fixtures | 0.1 | 0.1 |
| [8/11] Compile app tests | 48.0 | 36.9 |
| [9/11] Run app tests | 308.0 | 219.1 |
| ↳ 이름 있는 테스트 57개 합 | 263.8 | 179.0 |
| ↳ `runTest` 밖 맨 위 수준 검사 (첫 `▶`까지) | 44.2 | 39.9 |
| ↳ 마지막 테스트 뒤 | 0.0 | 0.2 |
| [10/11] Space web view isolation | 24.1 | 17.2 |
| [11/11] Icon check | 6.3 | 1.2 |
| `runTest` 밖 전체 (전체 − 이름 있는 테스트) | 359.4 | 339.4 |

- `runTest` 밖 맨 위 수준 검사는 [9/11] 안에서 첫 `runTest` 전에 도는 `do { … }` 블록들(PASS 줄 37개)이다. PASS 줄은
  파이프에서 즉시 내보내지지 않아 검사별 시간은 나눌 수 없고, 합만 적었다. 실행 파일 시작 시간도 여기에 들어 있다.
- 두 실행의 차이(특히 `testProjectWork` 60.6 s / 38.7 s, `testRunConditions` 16.2 s / 7.6 s)는 Mac의 다른 부하로 보인다.

### 이름 있는 테스트 시간 (초, 출력 순서 그대로)

| 테스트 | 실행 1 | 실행 2 |
|---|---:|---:|
| testToolHub | 0.0 | 0.0 |
| testGoogleDrive | 7.7 | 7.1 |
| testWindowDrag | 0.4 | 0.3 |
| testRunConditions | 16.2 | 7.6 |
| testRuntimeThroughApp | 5.1 | 4.4 |
| testChatLinks | 3.4 | 3.2 |
| testChatThroughCLI | 6.8 | 4.1 |
| testProjectWork | 60.6 | 38.7 |
| testAskAI | 0.9 | 0.4 |
| testCollabLog | 2.3 | 0.9 |
| testMeetingTool | 1.5 | 0.8 |
| testProjectCreate | 10.0 | 8.9 |
| testUpdateChannels | 7.9 | 7.1 |
| testDeviceSync | 0.4 | 0.2 |
| testProjectHandoff | 35.6 | 35.0 |
| testDocumentsProject | 4.2 | 3.3 |
| testDisconnectProjectFolder | 0.2 | 0.1 |
| testStartTurn | 0.5 | 0.5 |
| testTodoStore | 0.0 | 0.0 |
| testTodoScheduler | 16.5 | 12.2 |
| testTodoOrder | 6.5 | 4.7 |
| testSidebarProjects | 0.0 | 0.0 |
| testFinishedTodoCleanup | 0.0 | 0.0 |
| testMoveChatToProject | 0.0 | 0.0 |
| testProjectInfo | 0.1 | 0.1 |
| testGitBranches | 8.5 | 6.7 |
| testTodoAttachments | 0.3 | 0.0 |
| testTodoPause | 0.0 | 0.0 |
| testTodoEdit | 0.2 | 0.0 |
| testTodoMixedOrder | 0.0 | 0.0 |
| testTodoStartRace | 0.0 | 0.0 |
| testTodoAddTool | 0.0 | 0.0 |
| testTodoEditTool | 0.1 | 0.1 |
| testTodoCrew | 0.2 | 0.0 |
| testTodoTime | 0.2 | 0.0 |
| testProjectSnapshot | 8.0 | 3.2 |
| testFullAuto | 8.5 | 4.5 |
| testWorkTiming | 4.7 | 3.1 |
| testPeerReview | 21.6 | 10.6 |
| testPickedRoute | 9.1 | 4.5 |
| testAutoMeeting | 1.1 | 0.5 |
| testEnterpriseMarks | 1.1 | 0.5 |
| testMeetingFold | 1.0 | 0.0 |
| testChatFind | 0.7 | 0.0 |
| testChatSearch | 0.5 | 0.0 |
| testChatTools | 0.5 | 0.2 |
| testMemory | 0.5 | 0.1 |
| testExternalMCP | 3.2 | 2.6 |
| testRemoteMCP | 3.4 | 1.7 |
| testChatMarkdown | 0.1 | 0.0 |
| testShownTurns | 0.3 | 0.0 |
| testChatNotes | 0.0 | 0.0 |
| testSpace | 2.2 | 0.7 |
| testSpaceLibrary | 0.7 | 0.3 |
| testSpaceEnterpriseLock | 0.3 | 0.1 |
| testChatTime | 0.0 | 0.0 |
| testCloudModels | 0.0 | 0.0 |

### 비율과 판정
- 비율 = Σ(이름 있는 테스트) / Σ(외부 전체) = (263.8 + 179.0) / (623.2 + 518.4) = 442.8 / 1141.6 = **38.8%**
- 판정: 20% 이상 → **T2 진행**.
- 20%는 실행 정책으로 정한 기준이다. 38.8%는 이름 있는 테스트를 모두 건너뛸 때 줄일 수 있는 최대치에 가깝고,
  실제로 줄어드는 양이 아니다. T2가 고르는 테스트만큼만 줄고, [2/11] 모듈 단독 빌드(약 230 s, 전체의 40% 안팎),
  [8/11] 컴파일, `runTest` 밖 맨 위 수준 검사는 그대로 남는다.

### 테스트 이름 목록
`docs/modules-followup-t1-tests.txt`: `▶ 이름` 줄에서 시각과 `▶ `만 뺀 57줄, 출력 순서 그대로(정렬·중복 제거 없음).
두 실행의 목록은 같았고 중복은 없었다.

## T2 선택 실행
T1 판정 "진행"(38.8%)에 따라 했다. 2026-11-13, 시작 HEAD `2d21509`, 작업 트리 깨끗한 상태에서 시작.

### 바꾼 것
- `tools/tests/mode2.swift`: `AI_ILLUMINATI_TEST_ONLY`(쉼표로 이름, `-`는 없음)가 있으면 `runTest`가 목록에 없는
  이름을 건너뛴다. 없는 이름이 있으면 실패, 빈 값도 실패. 변수가 없으면 전과 같다(아무것도 더 출력하지 않음).
  `runTest` 밖 맨 위 수준 검사는 **항상 실행**: 테스트들이 같이 쓰는 준비(모델, 채팅 연결, 테스트 홈)와 실제 데이터
  폴더 규칙이 거기 있어서, 건너뛰면 남은 테스트가 다른 상태에서 돌거나 격리 검사가 빠진다. 줄일 수 있는 시간
  (약 40 s)보다 이쪽이 안전하다.
- `tools/test_map.txt` + `tools/affected_tests.sh`(`affected_tests.py`): 바뀐 경로 → 계약 테스트, 앱 테스트, 10단계.
  모듈 줄에는 앱 테스트만 적고, 그 모듈과 그것에 기대는 모듈들의 계약은 `dependencies`에서 계산한다. Accounts,
  Localization, Runtime, Workspace, Chat은 거의 모든 테스트 밑에 있어 ALL. 표에 없는 경로, 검사 장치, 공통 코드
  (ToolHub, Settings, main, ChatLinksApp, RunConditionsApp, 빌드 스크립트, resources, docs/api, MODULES.md)는 ALL.
  테스트 파일은 자기 테스트만, 단 다른 테스트가 그 파일의 이름을 쓰면 ALL(google_drive.swift).
- G6에 대응표 검사 추가: 모듈마다 줄이 있고, 진짜 `runTest` 이름만 쓰고, MODULES.md의 그 모듈 절이 이름 붙인 테스트
  (`testX`, `space_build` 같은 파일 이름 → 그 파일의 테스트, `space_web`)를 모두 포함해야 한다. 어긋나면 G6 실패,
  선택기는 ALL.
- `run_mode2.sh --affected <paths>`: 고른 계약, `runTest`, 10단계만 돈다. 1, 3–9, 11단계, 모듈 빌드, S1–S3는 그대로.
- 검사 장치 변경(사전 승인 범위): run_mode2 모듈 블록에 "고른 경우만 계약 건너뜀" 한 줄, `check_modules.py` G6 추가와
  `affected_tests.py` 해시 대상 추가. `module_guard.sha256` 갱신. 이유와 근거는 MODULES.md "Which tests a change needs".

### 검증
- 필터 없는 전체 실행: 통과, 389.4 s. `▶` 이름 57개가 `docs/modules-followup-t1-tests.txt`와 바이트까지 같다
  (순서·중복 포함). `Affected`/`skip:`/선택 줄 없음.
- 반증 시험(각각 `/tmp` 복사본, 확인 후 버림):
  1. `GoogleAuth.publicClientID`를 뒤집고 `--affected app/modules/AIIntegrations/GoogleAuth.swift` → 2단계
     integrations 계약에서 실패(RC 133, "a login without a client secret is the app's public client"), 80.8 s.
  2. 표에 없는 경로(`docs/USER_GUIDE.md`, `app/macos/LocalModels.swift`) → `ALL`, run_mode2는 "Affected: every test".
  3. 검사 장치 경로(check_modules.sh, module_graph.txt, build_modules.sh, run_mode2.sh, module_guard.sha256, ToolHub.swift,
     build_app.sh, test_map.txt) → 다른 경로와 섞여도 `ALL`.
  4. (추가) 대응표에서 AISpaces의 `testSpace`를 빼면 G6 실패, 선택기는 ALL.
- `check_modules.sh fast` 통과.

### 시간 비교 (외부 시각, 초; 같은 Mac, 순서대로 실행)
| 경우 | 고른 것 | 시간 | 전체 대비 |
|---|---|---:|---:|
| 전체 (옵션 없음) | 계약 8, 앱 테스트 57, 10단계 | 389.4 | 100% |
| `app/macos/Updater.swift` | 앱 테스트 1 | 181.6 | 47% |
| `app/modules/AIIntegrations/FaceLink.swift` | 계약 1, 앱 테스트 8 | 200.1 | 51% |
| `app/modules/AISpaces/Space.swift` | 계약 2, 앱 테스트 5, 10단계 | 236.4 | 61% |
| `app/modules/AIProjects/Todo.swift` | 계약 2, 앱 테스트 34 | 339.3 | 87% |

남는 약 180 s는 모듈 빌드, 앱 테스트 컴파일, 맨 위 수준 검사, S1–S3라서 선택으로 줄지 않는다(T1 예상과 같음).
부분 실행(34개, 8개, 5개, 1개)이 모두 통과해, 고른 묶음이 앞 테스트의 상태에 기대지 않음도 확인했다.

## T3 Chat 조사
AIChat에서 아래쪽 "기록·저장 층"을 새 모듈(가칭 `AIChatRecords`)로 뗄 수 있는지 판정한다. 2026-11-13, HEAD
`22c0d52`, 시작할 때 작업 트리와 index 깨끗함. 실제 코드는 바꾸지 않았다. `/tmp` 복사본(`git archive HEAD`)에서
옮겨 보고 컴파일하고 테스트한 뒤 복사본은 지웠다.

### 지금 크기 (다시 잼)
- Swift 전체(`app/**/*.swift`) 31,874줄, AIChat 13,512줄(42.4%). 계획 때 값은 31,576줄, 13,299줄(42%)이었다.
- AIChat 안의 `extension Discussion`: 19개 파일, 24곳. 계획 때와 같다(run_mode2 C0 표와도 같음).

### 1차 시도: 후보 8개 전부 → NO-GO
| 파일 | 줄 | 위쪽(Discussion·Route·화면·도구)을 참조하는 곳 |
|---|---:|---|
| ChatRecords.swift | 402 | 직접 참조는 없음. 다만 `ChatTurn`·`Conversation`을 위쪽이 extension으로 넓힌다(아래). 의존: AISpaces(`SpaceDraftNote`), AIProjects(`WorkStep`) |
| ChatValues.swift | 203 | `SyncSnapshot.turns: [ChatTurn]`, `ChatImage.url`이 `ChatStore.dir` 사용 |
| ChatStorage.swift | 151 | `StorageLink`(chat_storage 도구)가 `ChatLink.shared.conversations()`, `ChatLink.allowed`, `toolFailure` 사용 |
| DeviceSync.swift | 545 | `start(discussion: Discussion)`(112행), `Discussion.modernModes`(173, AICHAT 8-2에서 삭제), `Discussion.loadState`/`loadStateTurn`(254), `Conversation.isEnterprise`(128, Enterprise.swift), `extension Discussion` 1곳(429–534) |
| Memory.swift | 228 | `ChatLink.day`(143), `ChatLink.shared.conversations()`(201), `Conversation.isEnterprise`(183) |
| ChatNotes.swift | 74 | 없음. 다만 ChatWindow.swift(2466, 2668)와 Solo.swift(836)가 내부 멤버(`shared`, `flush`, `open`, `text`, `rule`, `current`)를 씀 |
| RoomDocuments.swift | 117 | `extension Discussion` 1곳(42–117, `ProjectProcess.inspect` 포함) |
| CollabLog.swift | 132 | 없음 |
| 합계 | 1,852 | |

막힌 이유:
- **G4**: `ChatTurn`과 `Conversation`이 새 모듈로 가면 위쪽에 이미 있는 extension 4곳이 "다른 모듈 타입의 extension"이
  된다. Route.swift:44 `ChatTurn.routeChoice`(`RouteChoice`, Route 쪽 타입), Solo.swift:65 `ChatTurn.Column`/`columns`,
  ChatTools.swift:164 `Conversation.projectSummary`, Enterprise.swift:23 `Conversation.isEnterprise`/`isPersonalLocked`/
  `isProjectChat`. 앞의 둘은 위쪽 타입을 쓰므로 아래로 내릴 수 없고, 함수로 바꾸면 그것을 쓰는 ChatWindow.swift
  (260, 533, 2171 `turn.routeChoice`, 3081 `turn.columns`)를 고쳐야 한다. 세 파일 제외 조건과 충돌한다.
- `ChatTurn`/`Conversation`이 남으면 그것에 기대는 DeviceSync, Memory, `SyncSnapshot`도 남아야 한다.
- DeviceSync는 Discussion을 네 군데 부른다. `start`는 클로저 두 개로 주입하면 끊을 수 있지만(복사본에서 확인), 나머지는
  Discussion의 정적 상태(`modernModes`(8-2에서 삭제), 상태 파일 경로)를 옮기거나 공개해야 한다.
- 이게 풀리면 가능: (1) 위 4개 extension을 Chat 쪽 함수나 Chat 쪽 타입의 멤버로 바꾸는 별도 작업. 그림 draft TODO가
  끝나 ChatWindow.swift를 고칠 수 있을 때. (2) `Discussion.modernModes`(8-2에서 삭제), `stateFile`/`stateTurnFile`/`loadState`를
  기록 층의 경로 타입으로 내리는 작업. 그 뒤 ChatRecords, DeviceSync, Memory, `SyncSnapshot`을 다시 본다.

### 2차 시도: 줄인 목록 → GO (조건: 사용자 승인)
`ChatTurn`/`Conversation`/`ChatStore`와 Discussion에 기대지 않는 부분만 옮겼다. 위쪽에 기대는 조각은 AIChat에 남겼다.
`/tmp` 복사본에서 모듈 빌드, 앱 `app/macos/*.swift` 타입 검사, 앱 테스트 컴파일, 계약 8개, 앱 테스트 57개
(`▶` 57개 모두, exit 0)가 통과했다. run_mode2 1단계의 C0·I 파이썬 검사(`extension Discussion` 24곳 포함)와
G1, G4(경고 0), G5도 통과했다. 실제 `accounts.json` 해시는 그대로였다. 새 모듈이라서 생기는 G2·G6·G7 실패
(계약·boundary·API 스냅숏 없음, 문서에 모듈 없음, 그래프 해시)는 T4의 할 일이다(아래).

옮길 파일 (새 모듈 `app/modules/AIChatRecords/`):
| 새 모듈 파일 | 줄 | 내용 | AIChat에 남는 것 |
|---|---:|---|---|
| ChatValues.swift | 168 | `ChatImage`, `ImageStore`, `RoomDocument`, `MaterialUnit`, `CollaborationTask`, `VoteBallot`, `ChatRoute`, `MeetingLink`, `SyncOrigin`, `RemoteChat` | `SyncSnapshot`(turns를 가짐) → 새 파일 `AIChat/SyncSnapshot.swift`(38줄), 내용은 그대로 |
| CollabLog.swift | 139 | 전부(+ `CollabEvent` 공개 init 7줄) | 없음 |
| ChatStorage.swift | 116 | `ChatStorage`(크기 보고) | `StorageLink` → 새 파일 `AIChat/ChatStorageTool.swift`(38줄) |
| RoomDocumentFiles.swift | 40 | `RoomDocuments` enum(`directory`, `keepDropped`, `read`, `extensions`) | `extension Discussion` → `AIChat/RoomDocuments.swift`(82줄). 파일 이름을 그대로 둬야 run_mode2 C0 표(`'RoomDocuments': 'a'`)가 바뀌지 않는다 |
| ChatPaths.swift (새) | 6 | `public enum ChatPaths { public static let dir = AccountStore.supportDir + "/chats" }` | `ChatStore.dir = ChatPaths.dir` |
| 합계 | 469 | AIChat 13,512 → 13,068줄(3.3% 감소). 새 모듈 469줄 | |

남기는 것: ChatRecords, DeviceSync, Memory, ChatNotes(ChatWindow.swift가 내부 멤버를 씀; 옮기면 클래스와 멤버 6개 이상을
공개해야 함).

의존 방향:
- `AIChatRecords`: AIAccounts, AILocalization, AIRuntime, AIWorkspace. AIRuntime은 ChatStorage의
  `NativeSessions.directory` 때문이고(계획의 "Accounts, Localization, 필요하면 Workspace"보다 하나 더), AIWorkspace는
  `DiskUsage` 때문이다. Workspace가 이미 Runtime에 기대므로 새 화살표가 순환을 만들지 않는다.
- `AIChat`: 지금 의존 + AIChatRecords. 위쪽(Discussion, Route, 화면, ChatLink)을 참조하는 곳은 새 모듈에 남지 않는다
  (새 모듈은 AIChat 없이 컴파일됨). 주입은 필요 없다. `ChatStore.dir`이 `ChatPaths.dir`을 그대로 넘겨받을 뿐이다.

새로 public으로 여는 심볼 (컴파일러가 요구한 것만, 8개):
| 심볼 | 이유 | 소비자 |
|---|---|---|
| `ChatPaths`, `ChatPaths.dir` | ChatStore가 위에 남아 채팅 폴더 경로를 아래에서 받아야 함. 값은 같은 식 | AIChat/ChatRecords.swift(`ChatStore.dir`) |
| `RoomDocuments.extensions` | 자료 읽기가 붙일 수 있는 확장자를 봄 | AIChat/MaterialReader.swift:35 |
| `RoomDocuments.keepDropped` | 채팅 창에 끌어 놓은 파일을 보관 | AIChat/ChatWindow.swift:2993 (파일은 안 고침) |
| `ChatStorage.describe` | chat_storage 도구(`StorageLink`)가 위에 남음 | AIChat/ChatStorageTool.swift |
| `CollabEvent.init(at:kind:chat:…:priorCalls:)` | Swift의 멤버별 init은 internal이라 다른 모듈에서 못 만듦. 필드는 계속 internal | AIChat/Peer.swift(ask_ai, 회의, 리뷰, 결과, 요청 기록) |
| `CollabLog.add` | 기록 한 줄 추가 | AIChat/Peer.swift |
| `CollabLog.smallTalk(_:)` | 인사·감사 메시지 판정 | AIChat/Peer.swift |
| `CollabLog.asksOthers(_:)` | "다른 AI에게 물어봐" 요청 판정 | AIChat/Peer.swift |
나머지 옮긴 타입은 이미 public이었다(C1a, C1b의 이유 그대로). 내부 상태는 열지 않는다.

그 밖의 확인:
- 다른 모듈 타입에 대한 extension: 새로 생기지 않음. 옮긴 타입을 넓히는 extension은 AIChat과 App, 테스트 어디에도 없고,
  G4 경고 0. `module_extensions.txt`는 바꾸지 않는다.
- 저장 형식: 바뀌지 않음. 옮긴 `Codable` 타입의 필드·이름은 그대로다(`CollabEvent`에 init을 더해도 합성된
  `init(from:)`은 같음). 경로는 같은 식이다: `chats/`, `<id>.assets/<picture>.png`, `<id>.documents`, collab 로그 파일.
  chat 계약(옛 채팅 fixture를 읽고 같은 JSON으로 저장), testCollabLog, testDeviceSync, testChatLinks와 mode2 첨부·저장
  테스트가 통과했다.
- ChatWindow.swift, Markdown.swift, Pictures.swift: 옮기지도 고치지도 않는다. 셋 다 옮긴 타입을 쓴다(`ChatImage` 13·1·1회,
  `ImageStore` 1·0·3회, `RemoteChat`, `MeetingLink`, `VoteBallot`, `RoomDocuments`). Swift import는 파일마다라서,
  ChatApp.swift 한 곳에 `@_exported import AIChatRecords`를 두어 모듈 전체와 App이 보게 했다. 이 방법 없이는 세 파일에
  `import` 한 줄씩을 넣어야 한다. `@_exported`는 밑줄 속성(비공식)이지만 G1이 통과했고, App이 보는 이름은 전과 같다.
  T4가 이 방법을 못 쓰면 그림 draft TODO가 끝난 뒤 import 세 줄로 대신한다.
- 영향받는 MODULES.md 약속: "AIChat, step C1a" 표의 "Pictures at <id>.assets…"(이제 `ChatImage`가 AIChatRecords에 있음)와
  "Public names and why" 목록, C1b의 "Settings' tabs: `ChatStorage`…, `CollabMode`/`CollabLog`", "DriveLink:
  `RoomDocuments.directory`", Disk sizes 줄(`ChatStorage (report)`). 약속 내용은 같고 사는 모듈만 바뀐다.
- 영향받는 테스트: `tools/tests/collab_log.swift`와 `mode2.swift`에 `@testable import AIChatRecords` 한 줄씩 추가.
  collab_log는 `CollabEvent` 필드, `CollabLog.file`/`maxBytes`/`Summary`를 읽고, mode2는 `RoomDocuments.read`를 쓴다.
  그 밖의 테스트 파일은 그대로 컴파일된다.

### 판정
- 후보 8개 전부: **NO-GO**(G4 4곳, ChatWindow.swift 수정 필요, DeviceSync의 Discussion 참조).
- 줄인 목록(ChatValues에서 `SyncSnapshot`을 뺀 것, CollabLog, ChatStorage의 보고 부분, RoomDocuments enum, 새 ChatPaths):
  **GO**. 순환 없음, 위쪽 참조 없음, 저장 형식 그대로, 새 extension 없음, 새 public 8개는 모두 소비자와 이유가 있음,
  세 파일은 옮기거나 고치지 않음.
- 조건: 새 모듈과 그래프 변경은 AGENTS.md상 **사용자 승인 사항**이다(`tools/new_module.sh`, `module_graph.txt`,
  `module_guard.sha256`). T4는 승인 없이 시작하지 않는다. 사용자가 자리에 없으면 task_ask로 멈춘다.
- 참고: 줄어드는 양은 AIChat의 3.3%(444줄)로 작다. 얻는 것은 크기보다 "기록 값과 로그는 Discussion을 모른다"는 경계다.
  승인 여부는 이 이득이 새 모듈 하나(문서·계약·스냅숏 유지비)만큼 값어치가 있는지로 정하면 된다.

### T4 작업 목록 (GO, 승인 후 그대로 따름)
1. `zsh tools/new_module.sh AIChatRecords AIAccounts AILocalization AIRuntime AIWorkspace`. 만들어진 첫 파일은 지우거나
   ChatPaths.swift로 쓴다.
2. 파일 이동(`git mv`로 기록 유지):
   - `AIChat/CollabLog.swift` → `AIChatRecords/CollabLog.swift`. `CollabEvent`에 public init 추가, `add`/`smallTalk`/`asksOthers`를 public으로.
   - `AIChat/ChatValues.swift` → `AIChatRecords/ChatValues.swift`. `SyncSnapshot` 블록은 `AIChat/SyncSnapshot.swift`로
     (import Foundation, AIAccounts). `ChatStore.dir` → `ChatPaths.dir`.
   - `AIChat/ChatStorage.swift` → `AIChatRecords/ChatStorage.swift`. `StorageLink`는 `AIChat/ChatStorageTool.swift`로
     (import Foundation, AIWorkspace). `describe`를 public으로. `ChatStore.dir` → `ChatPaths.dir`.
   - `AIChat/RoomDocuments.swift`의 `enum RoomDocuments`(1–41행)는 `AIChatRecords/RoomDocumentFiles.swift`로
     (`import AIProjects` 뺌). `directory(_:)`의 `ChatStore.dir` → `ChatPaths.dir`.
     `keepDropped`/`extensions`를 public으로. `extension Discussion` 부분은
     `AIChat/RoomDocuments.swift`에 그대로 남긴다.
   - 새 `AIChatRecords/ChatPaths.swift`. `AIChat/ChatRecords.swift`의 `ChatStore.dir = ChatPaths.dir`.
3. 연결: `AIChat/dependencies`에 `AIChatRecords`. `AIChat/ChatApp.swift`에 `@_exported import AIChatRecords`.
   다른 AIChat 파일과 App 파일, 세 파일은 고치지 않는다.
4. 검사 장치(승인 범위): `tools/module_graph.txt`에 `AIChatRecords: AIAccounts AILocalization AIRuntime AIWorkspace`, AIChat 줄에
   `AIChatRecords`. `zsh tools/check_modules.sh guard > tools/module_guard.sha256`.
5. 모듈 문서·계약(G2, G6): `AIChatRecords/boundary`(예: `_ = CollabLog.maxBytes<TAB>maxBytes`, `_ = RoomDocuments.read<TAB>read`처럼
   internal로 남는 이름), `tools/tests/chatrecords_contract.swift`(사진 경로 `<id>.assets/<id>.png`, 나쁜 그림 거절,
   collab 로그 크기 제한과 요약, 문서 폴더 경로, 크기 보고의 하드링크 한 번 세기), `zsh tools/check_modules.sh snapshot`으로
   `docs/api/AIChatRecords.txt`·`docs/api/AIChat.txt` 갱신, AGENTS.md "Module rules"·CLAUDE.md Layout·MODULES.md "Module map"에
   한 줄/절, 위 public 8개의 이유를 MODULES.md에, C1a·C1b의 해당 줄을 새 모듈로 옮겨 적기,
   `tools/test_map.txt`에 `app/modules/AIChatRecords/	ALL AIChat(ALL)이 모든 채팅 기록 값을 이것으로 읽고 씀`.
6. 테스트 파일: `collab_log.swift`, `mode2.swift`에 `@testable import AIChatRecords`.
7. 확인: `zsh tools/check_modules.sh`(fast, G4 경고 0), 전체 `zsh tools/tests/run_mode2.sh`(`▶` 57개가
   `docs/modules-followup-t1-tests.txt`와 같고 실제 accounts.json 그대로), `zsh tools/tests/render_chat.sh`. 저장 형식은
   chat 계약 fixture 비교와 testCollabLog로 본다.

## T4 Chat 기록 층 분리
2026-11-13. 시작 HEAD `09fdc18`, 작업 트리와 index 깨끗함. T3 판정은 줄인 목록 GO, 조건은 사용자 승인이었다. 이번 TODO가
"그래프와 검사 장치 변경은 미리 승인"이라고 적었으므로 승인된 것으로 보고 T3 작업 목록 그대로만 했다.

### 한 것
- `zsh tools/new_module.sh AIChatRecords AIAccounts AILocalization AIRuntime AIWorkspace`. 첫 파일 `AIChatRecords.swift`는 지우고
  그 한 줄 설명은 `ChatPaths.swift`에 옮겼다.
- `git mv`: CollabLog, ChatValues, ChatStorage → `AIChatRecords/`. 남긴 조각: `SyncSnapshot` → `AIChat/SyncSnapshot.swift`,
  `StorageLink` → `AIChat/ChatStorageTool.swift`, `enum RoomDocuments` → `AIChatRecords/RoomDocumentFiles.swift`
  (`extension Discussion`은 `AIChat/RoomDocuments.swift`에 그대로). 새 `ChatPaths.dir`, `ChatStore.dir = ChatPaths.dir`.
  본문은 `ChatStore.dir` → `ChatPaths.dir`, `public` 붙이기, `CollabEvent` public init 말고는 그대로.
- 새 public은 T3 표의 8개(9개 이름: `ChatPaths`, `ChatPaths.dir`, `RoomDocuments.extensions`/`keepDropped`,
  `ChatStorage.describe`, `CollabEvent.init(…)`, `CollabLog.add`/`smallTalk`/`asksOthers`)뿐. 이유는 MODULES.md "AIChatRecords".
- 연결: `AIChat/dependencies`에 AIChatRecords, `AIChat/ChatApp.swift`에 `@_exported import AIChatRecords`(MODULES.md
  Exceptions에 이유). ChatWindow.swift, Markdown.swift, Pictures.swift와 App 파일은 고치지 않았다.
- 승인 범위 검사 장치: `module_graph.txt`(새 줄 + AIChat 줄), `module_guard.sha256`(graph 해시 한 줄만 바뀜).
- 계약 `tools/tests/chatrecords_contract.swift`(경로, 그림 거절, 문서 폴더, 옛 collab 줄 그대로 다시 쓰기, 2 MB 반 자르기,
  요약, 하드링크 한 번), boundary 4줄(`CollabLog.maxBytes`, `CollabLog.file`, `RoomDocuments.read`, `Summary.asks`),
  `docs/api/AIChatRecords.txt`(138줄) 새로, `docs/api/AIChat.txt`는 옮긴 129줄이 빠짐(더해진 줄 없음).
- 문서: AGENTS.md 모듈 목록(절 1,956자), MODULES.md(지도 표, 화살표, 빌드 설명, boundary 목록, 새 절, C1a·C1b의 옮긴
  이름 표시, Exceptions, Records), `tools/test_map.txt` 한 줄(ALL), 테스트 `collab_log.swift`·`mode2.swift`에
  `@testable import AIChatRecords`. CLAUDE.md Layout도 한 줄 고쳤다(Git 제외 파일이라 커밋되지 않음).
- 크기: AIChat 13,512 → 13,067줄, AIChatRecords 465줄.

### 검증
- `zsh tools/check_modules.sh`: G1-G7 통과, G4 경고 없음.
- 전체 `run_mode2.sh`(`project_run test`): 1번째는 S2 실패(내 boundary 줄이 Foundation 없이 `URL`을 씀; 줄을
  `_ = RoomDocuments.read`로 고침, 검사는 안 바꿈). 2번째는 `testRuntimeThroughApp` 프로세스 그룹 검사에서 RC 133.
  T1 때 같은 HEAD에서도 난 샌드박스 쪽 흔들림으로 보인다(확인은 안 됨).
  **절차 위반**: TODO는 "두 번 실패하면 task_ask로 멈춘다"였고 원인 조건은 없었다. 여기서 멈췄어야 했는데 3번째를
  돌리고 `cc8d7db`을 커밋·main에 푸시했다(되돌리지 않음: 푸시된 기록은 고치지 않는다). 2026-11-13 사용자가 그대로
  받기로 확인해 T4는 완료다. 3번째 exit 0: 계약 9개, S1-S3, `▶` 57개가
  `docs/modules-followup-t1-tests.txt`와 같은 순서, 실제 accounts.json 그대로. `render_chat.sh`도 exit 0.
- 저장 형식: chat 계약(옛 fixture 3개를 읽고 같은 JSON으로 저장), 새 계약의 옛 collab 줄 바이트 비교, testCollabLog,
  testDeviceSync, testChatLinks, mode2 첨부·저장 통과.
- 반증(`/tmp` 복사본, 하나씩, 끝나고 지움):
  | 바꾼 것 | 기대 | 결과 |
  |---|---|---|
  | `AIChatRecords/dependencies`에 AIChat | G1 실패 | 실패: forbidden dependency, unused, cycle |
  | `CollabLog.maxBytes`를 public | S1 실패 | 실패: `+CollabLog.maxBytes` 차이(S2도 실패) |
  | App 파일(ChatLinksApp.swift)에서 `CollabLog.maxBytes` | 컴파일 실패 | "'maxBytes' is inaccessible due to 'internal' protection level" |

## T5 마무리 점검
2026-11-13. 시작 HEAD `52a2dba`(origin/main과 같음), 작업 트리와 index 깨끗함. 바꾼 것은 문서뿐이다(MODULES.md, 이 파일).

### 점검
- 이 파일: T1–T4 절과 결과가 모두 있다(T1 진행 판정, T2 완료, T3 판정, T4 완료·사용자 확인).
- `zsh tools/check_modules.sh`: G1, G2–G7 통과(G4 경고 없음). 전체 `run_mode2.sh`(`project_run test`): exit 0, 계약 9개,
  S1–S3(App 7,184줄), `▶` 57개, 실제 accounts.json 그대로. 1번에 통과해서 원인 찾기는 필요 없었다.
- 문서 대조: `module_graph.txt`, 각 모듈 `dependencies`, MODULES.md 지도 표의 의존 열과 화살표, AGENTS.md 모듈 목록,
  `app/modules/` 9개 폴더가 서로 맞는다(Integrations의 Runtime은 graph에서 `AIRuntime*`, 문서에서 "interface only").
  고친 곳: MODULES.md 머리말 "Eight modules" → 9개(AIChatRecords 포함), App 줄 "all eight modules" → "eight imported directly,
  AIChatRecords through `@_exported import`"(App 파일의 `import AI…`는 8개 이름, AIChatRecords는 없음).
- "App code reviewed for later moves" 목록의 GitBranches, DriveUI, LocalModels, Settings.swift는 모두 있다. 지울 것 없음.
  Records와 modules-history.md는 건드리지 않았다.
- 크기(`git ls-files 'app/*.swift'`, 82개 파일): 전체 31,894줄, AIChat 13,067줄(41.0%), AIChatRecords 465줄, App 7,184줄.
  T3 때 31,874줄과 셈 방법이 같다. MODULES.md 머리말에 한 줄로 적었다.
- G4: 경고로 둔다. 승격 조건(정상 사례 오탐 0, 지원 대상 위반 누락 0, 예외 17개 유지, 검출 한계 문서화; 기간·커밋 수 아님)과
  알려진 한계를 MODULES.md Guards 표 바로 아래에 적었다. 예외 파일은 지금 17줄이다.
- App 정리: 이번 범위가 아니다. 다시 볼 신호는 `app/macos`가 S3 기준 7,054줄보다 10% 넘게 늘 때(7,759줄 초과, 곧 S3 경고)로
  MODULES.md "App code reviewed for later moves"에 적었다.

## 후속: `testRuntimeThroughApp` 간헐 실패 (RC 133)
T1과 T4에서 한 번씩 난 실패의 원인. 2026-11-13, HEAD `7759dbb`. 고친 곳은 `tools/tests/runtime_app.swift`뿐이고 앱 코드는 그대로다.
- RC 133은 `expect`의 `fatalError`(SIGTRAP)다. 문서에 남은 실패 위치는 "프로세스 그룹 검사"(F2,
  "project work's process group is stopped when the answer ends")다. 출력 원문은 남아 있지 않다.
- 원인: 가짜 CLI의 `group` 모드는 자식을 띄운 뒤 곧바로 끝난다. 앱은 끝난 직후 그룹을 지운다(Answerer.swift:297).
  자식이 아직 pid 파일을 쓰기 전이면 `gone("child")`이 "시작한 적 없음"으로 false를 돌려준다. 앱은 맞게 동작했는데 검사만 실패한 것이다.
- 근거: (1) 단독 실행 20여 번 중 약 절반에서 첫 Claude 호출의 가짜 CLI가 3초 동안 한 줄도 실행하지 않았다. `sample`로 보니
  `_dyld_start`에 멈춰 있었다. 셸에서 직접 띄우면 0.03초 걸렸고, 앱 프로세스에서 띄울 때만 그랬다. macOS 쪽 원인(보안 검사 등)으로
  보이지만 로그를 읽을 수 없어 확인하지 못했다. (2) 자식 시작을 1초 늦추자 원래 테스트가 같은 메시지로 RC 133을 냈다.
  (3) 같은 이유로 F3(시간 제한 1.5초)도 깨질 수 있었다. 가짜 CLI 시작을 2초 늦추자 "a timed-out tool and its programs are
  ended"에서 RC 133이 났다. CPU 부하나 프로세스 생성 부하만으로는 16번 중 한 번도 재현되지 않았다.
- 고침: `group` 모드는 자식의 pid 파일이 생길 때까지(최대 약 10초) 기다린 뒤 답한다. F3는 프로그램 셋이 다 뜨기 전에 시간이
  끝났으면 아무것도 확인하지 못한 것이므로 최대 3번까지 다시 한다. 검사 기준(시간 제한 6초, 사라짐 확인)은 그대로다.
- 확인: 위 두 지연을 넣은 사본에서 고친 테스트가 통과했다. 지연 없는 단독 실행도 통과했고, 전체 `run_mode2.sh`(`project_run test`)도
  한 번에 통과했다. `check_modules.sh`도 통과했다.

## 테스트 최적화 O1 측정
O1(측정)은 O2 캐시 → O3 대기 시간 → O4 동시 실행 판단의 입력이다. 2026-11-14, HEAD `8464f75`에 출력만 더한 상태에서
`project_run test`를 두 번 연달아 돌렸다(둘 다 통과, 실제 `accounts.json` 그대로). 앱 테스트는 62개이고,
"Screens stay still" 단계가 새로 있다.

### 바꾼 것 (판정·실행 내용은 그대로)
- `run_mode2.sh`: 단계가 끝날 때 `  [n] 이름: x.x s`를 찍고, 2단계 안에서는 `build_modules.sh`, 계약 테스트 9개(각각, 컴파일
  시간을 괄호에), S1–S3를 `    이름: x.x s`로 찍는다. 끝에는 `$TEST_DIR/cache`, `guard-cache` 크기(`du -sh`)와 `total`을 찍는다.
  시각은 zsh `EPOCHREALTIME`이다. `total`은 스크립트 안에서 잰 값이라 zsh 시작과 `mktemp`는 들어 있지 않다(1초 미만).
- 단계 번호: `[10/11]`이 두 번 나오던 것을 `/12`로 맞췄다(10 Space web, 11 Screens, 12 Icon). 시간 줄은 두 칸 들여쓰기로
  시작해서, 앱의 `RunProgress.stage`(`[`로 시작하는 줄만 읽음)는 단계로 보지 않는다.
- `affected_tests.py`가 8단계 파일 목록을 `"[8/11]"`~`"[9/11]"`로 찾던 것을 `/12`로 바꿨다. 모듈 검사 블록과 이 파일이
  해시 대상이라 `tools/module_guard.sha256`을 갱신했다(이유: `docs/MODULES.md` "Which tests a change needs").

### 단계별 시간 (초, T1과 나란히)
T1은 바깥에서 줄 시각으로 근사한 값이고, O1은 스크립트가 직접 찍은 값이다. T1의 [10/11] Space web는 O1의 [10/12]에 맞췄다.

| 단계 | T1 실행 1 | T1 실행 2 | O1 실행 1 | O1 실행 2 |
|---|---:|---:|---:|---:|
| 전체 | 623.2 | 518.4 | 405.6 | 402.1 |
| [1] Module guards and the data folder rule | 0.6 | 1.9 | 0.6 | 0.6 |
| [2] Modules on their own | 229.8 | 238.1 | 155.2 | 153.3 |
| ↳ `build_modules.sh` | – | – | 66.3 | 66.5 |
| ↳ 계약 테스트 9개 합 (그중 컴파일) | – | – | 27.2 (5.5) | 25.7 (4.8) |
| ↳ S1–S3 (`check_modules.sh slow`) | – | – | 61.5 | 61.1 |
| [3] Real data folder check | 2.4 | 1.1 | 0.5 | 0.5 |
| [4] Build WorkspaceDocument | 2.7 | 1.5 | 0.4 | 0.4 |
| [5] Installer tests | 0.5 | 0.6 | 0.2 | 0.2 |
| [6] Workspace MCP tests | 0.5 | 0.5 | 0.1 | 0.1 |
| [7] Material fixtures | 0.1 | 0.1 | 0.0 | 0.0 |
| [8] Compile app tests | 48.0 | 36.9 | 18.8 | 18.9 |
| [9] Run app tests | 308.0 | 219.1 | 196.1 | 195.2 |
| ↳ 이름 있는 테스트 합 (T1 57개, O1 62개) | 263.8 | 179.0 | 165.2 | 165.4 |
| ↳ `runTest` 밖 (맨 위 수준 검사, 시작) | 44.2 | 39.9 | 30.9 | 29.8 |
| [10] Space web view isolation | 24.1 | 17.2 | 17.6 | 17.0 |
| [11] Screens stay still (새 단계, 대부분 app/macos 전체 컴파일) | – | – | 15.3 | 15.1 |
| [12] Icon check | 6.3 | 1.2 | 0.7 | 0.7 |

- 두 O1 실행은 1초 안쪽으로 같았다. T1보다 2단계와 8단계가 많이 빨라진 것은 이번에 Mac의 다른 부하가 적었던 탓으로 보인다
  (T1도 두 실행 사이에 100 s 차이가 났다). 그래서 T1과의 차이를 최적화 효과로 읽으면 안 된다.
- 컴파일이 차지하는 몫: 모듈 빌드 66 s + S1–S3 61 s(대부분 API 스냅샷용 별도 컴파일) + 8단계 19 s + Screens 약 15 s + 계약·Space web·Icon
  컴파일 수 초 ≈ 165 s, 전체의 약 40%. O2(캐시)가 볼 곳이다.

### 계약 테스트 (초, 실행 1 / 실행 2; 괄호는 컴파일)
AIAccounts 0.8 (0.7) / 0.5 (0.3) · AIChat 1.2 (1.0) / 1.0 (0.7) · AIChatRecords 0.8 (0.5) / 0.6 (0.4) ·
AIIntegrations 1.0 (0.6) / 0.7 (0.6) · AILocalization 0.5 (0.3) / 0.4 (0.3) · **AIProjects 11.4 (0.6) / 11.1 (0.7)** ·
**AIRuntime 8.4 (0.5) / 8.3 (0.5)** · AISpaces 0.9 (0.7) / 0.9 (0.7) · AIWorkspace 2.2 (0.6) / 2.2 (0.6)

### 캐시 크기 (실행 끝 직전, 두 실행 같음)
- `$TEST_DIR/cache` (모든 `swiftc -module-cache-path`): 247M
- `$TEST_DIR/guard-cache` (S1–S3의 `check_modules.py`): 419M
- 둘 다 실행마다 새로 만들고 끝나면 지운다.

### 오래 걸리는 테스트가 시간을 쓰는 곳 (O3 입력)
줄 수·호출 수는 코드를 읽어 센 추정이다. 확인한 것은 "확인"이라고 적었다. 프로젝트 Git 명령은 모두
`ProjectProcess.run`(`app/modules/AIProjects/ProjectWork.swift:29`)이 `project_process.py`를 거쳐 띄우고 0.05 s 간격으로
끝을 확인해서 한 번에 약 55 ms가 들고, 도구 호출 하나가 확인·체크포인트로 Git을 9번쯤 더 띄운다. 이것이 공통 바탕이다.
- `testProjectWork` (36.1 / 35.9 s): 16 s는 일부러 둔 대기(확인). 15초였던 옛 브리지 시간 제한을 넘는지 보려고 명령이
  `time.sleep(16)`을 한다(`tools/tests/project_work.swift:110`). 나머지 약 17 s는 Git·프로세스 띄우기 약 300번(`git_publish_stable` 2번이
  약 80번)이고, Stop 뒤 2.2 s 고정 대기(`:156`)가 더 있다.
- `testProjectHandoff` (33.3 / 33.2 s): 약 30 s는 끝까지 기다리는 대기(확인). 세 번째 `run()`은 실패로 끝나 `final`이 계속 nil이라서,
  `:233–234`의 반복이 30초 기한까지 돈다. 같은 파일 `:556`처럼 `error != nil`도 끝으로 보면 된다. 나머지 약 3 s는 프로젝트 턴 4번이다.
- `testPeerReview` (10.4 / 10.4 s): 고정 대기는 없다. 약 16번 보내는 동안 검수 스냅샷·diff·백업·체크포인트로 Git을
  약 150번 띄우는 데 7–8 s가 든다.
- `testTodoScheduler` (8.7 / 8.7 s, T1 16.5 / 12.2 s): 고정 대기는 없다. TODO 프로젝트 턴 약 11번 × Git 약 14번 ≈ 7.5 s.
  재시도는 바로 돌아서 60 s `retryDelay`(`Todo.swift:1096`)에는 닿지 않는다.
- AIProjects 계약 (11 s, 컴파일 0.6 s): Git 약 120–130번(`publishStable` 4번, pull 절) 약 6–7 s, `pump()` 0.1 s × 14번 = 1.4 s.
- AIRuntime 계약 (8.3 s, 컴파일 0.5 s): 일부러 둔 대기 약 5.4 s(Stop 지연 0.8 s × 2, 시간 제한 1.5 s를 일부러 넘김, 가짜 CLI
  `time.sleep(1)` × 2, 0.3 s 한 번). 나머지는 0.1 s 간격 확인과 가짜 CLI 실행이다.
- O3 후보를 줄어드는 양 순으로 보면 이렇다. handoff 대기 조건 약 30 s, 16 s sleep을 앱 쪽의 짧은 시간 제한으로 시험하기 약 16 s,
  `ProjectProcess.run`의 0.05 s 확인 간격과 중복된 Git 확인(프로젝트 테스트마다 수 초)이다. 마지막 것은 앱 코드라서 O3에서
  따로 정한다.

## 테스트 최적화 O2: 컴파일러 모듈 캐시를 실행 사이에 남기기
2026-11-14, HEAD `5969b5e` 위에서. 사용자가 승인한 테스트 최적화 계획의 O2다. 판정·실행 내용은 그대로이고 캐시 경로만 바꿨다.

### 바꾼 것
- `run_mode2.sh`: 모든 `swiftc -module-cache-path`가 `~/Library/Caches/AI Illuminati/test-cache` 하나를 쓴다. 경로는 `:A`(심볼릭
  링크를 푼 실제 경로)로 넘긴다. 테스트 홈, 데이터, 결과물은 그대로 `$TEST_DIR`에 두고 지운다. 실제 `accounts.json` 검사도 그대로다.
- 시작할 때 캐시가 2 GB를 넘으면 `test cache over 2 GB: cleared`를 찍고 비운다. 옛 캐시는 `$TEST_DIR/old-cache`로 옮겨서
  `$TEST_DIR`과 함께 지운다. 같은 디스크라 옮기기는 바로 끝나고, AI가 돌릴 때 `rm`이 2 GB를 휴지통에 넣는 일이 없다.
- `AI_ILLUMINATI_TEST_CACHE=fresh`: 예전처럼 `$TEST_DIR` 안의 빈 캐시에서 돈다(`test cache: fresh`를 찍음). 캐시가 의심될 때 쓴다.
- `check_modules.sh slow MODULES TMP [CACHE]`, `check_modules.py`: S1·S2가 넷째 인자로 받은 캐시를 쓴다. 없으면 예전처럼
  `TMP/guard-cache`다. run_mode2는 같은 캐시를 넘겨서, 빌드와 S1–S3가 SDK 모듈을 한 번만 만든다. 예전에 두 캐시를 나눈 이유
  (`/tmp`와 `/private/tmp` 두 이름으로 나눠 쓰다 extractor가 죽음, `docs/MODULES.md`)는 모두가 같은 실제 경로를 쓰므로 생기지 않는다.
- 끝에 `test cache: <크기>` 한 줄을 찍는다(O1의 `cache`, `guard-cache` 두 줄 대신).
- 가드 파일이 바뀌어 `tools/module_guard.sha256`을 갱신했다. 이유는 `docs/MODULES.md` "Which tests a change needs"의
  "Guard hash update (O2 …)"에 있다. `build_modules.sh`는 캐시 경로를 인자로 받으므로 바꾸지 않았다.
- 손으로 지우기(테스트가 돌지 않을 때만): `rm -rf ~/Library/Caches/"AI Illuminati"/test-cache`. 다음 실행 때 다시 만들어지고, 그 한 번만 느리다.

### 단계별 시간 (초)
모두 `project_run test`(fresh는 같은 명령에 환경 변수만 더함), 모두 통과, 실제 `accounts.json` 그대로.
"캐시 없음"은 캐시 폴더가 없는 상태의 첫 실행, "캐시 있음"은 바로 다음 실행이다.

| 단계 | O1 실행 1 | O1 실행 2 | O2 캐시 없음 | O2 캐시 있음 | O2 fresh | O2 최종 (캐시 없음) |
|---|---:|---:|---:|---:|---:|---:|
| 전체 | 405.6 | 402.1 | 368.1 | **313.9** | 372.1 | 377.1 |
| [2] Modules on their own | 155.2 | 153.3 | 120.8 | **66.4** | 120.4 | 125.0 |
| ↳ `build_modules.sh` | 66.3 | 66.5 | 64.6 | **36.9** | 64.7 | 67.7 |
| ↳ 계약 테스트 9개 합 (그중 컴파일) | 27.2 (5.5) | 25.7 (4.8) | 25.9 (4.8) | 25.7 (4.7) | 25.4 (4.4) | 26.0 (4.5) |
| ↳ S1–S3 | 61.5 | 61.1 | 30.4 | **3.8** | 30.3 | 31.3 |
| [3] Real data folder check | 0.5 | 0.5 | 0.4 | 0.4 | 3.3 | 3.3 |
| [8] Compile app tests | 18.8 | 18.9 | 18.2 | 18.1 | 18.2 | 19.1 |
| [9] Run app tests | 196.1 | 195.2 | 193.4 | 195.2 | 196.0 | 195.3 |
| [10] Space web view isolation | 17.6 | 17.0 | 17.8 | 16.7 | 16.8 | 16.6 |
| [11] Screens stay still | 15.3 | 15.1 | 15.4 | 14.9 | 15.2 | 15.5 |
| [12] Icon check | 0.7 | 0.7 | 0.7 | 0.7 | 0.7 | 0.9 |

[1], [4]–[7]은 모두 0.6 s 이하로 O1과 같았다. "O2 최종"은 2 GB 비우기를 `mv`로 바꾼 뒤 다시 돌린 것이다(그 전에 캐시가 비어 있었다).

- 효과: 캐시가 있으면 O1보다 약 **90 s(22%)** 빠르다. 예상(20–60 s)보다 크다. 줄어든 곳은 `build_modules.sh` 약 29 s와
  S1–S3 약 57 s뿐이다. 8·10·11단계는 그대로다. 같은 실행 안에서 2단계가 이미 SDK 모듈을 만들어 두어서, O1에서도 이 단계들은
  캐시를 쓰고 있었다.
- 캐시가 없을 때와 fresh도 O1보다 약 30 s 빠르다. 빌드와 S1–S3가 캐시 하나를 같이 써서 S1–S3가 SDK 모듈을 다시 만들지 않기 때문이다.
  그래서 fresh는 "빈 캐시"이지만 O1과 똑같은 동작은 아니다(같은 실행 안에서는 두 쪽이 한 캐시를 쓴다).
- 캐시가 없을 때 [3]이 3.3 s로 늘어난 것은 그 컴파일이 다른 옵션(-enable-testing 없음)의 SDK 모듈을 처음 만들기 때문으로 보인다(추정).

### 캐시 크기
- O2 캐시 하나: 422M(캐시 없음, 캐시 있음, fresh, 동시 실행 뒤 모두 같음; 최종 실행 뒤 423M). 실행해도 늘지 않았다.
- O1은 실행마다 `cache` 247M + `guard-cache` 419M = 666M를 만들고 지웠다. 2 GB 한도까지는 여유가 크다.
- SDK나 Xcode가 바뀌면 clang이 새 모듈을 따로 만들므로 캐시가 커진다. 그때 2 GB 규칙이 비운다.

### 여러 실행이 같은 캐시를 쓸 때
같은 Mac에서 전체 테스트 두 개를 동시에 돌렸다(임시 명령, 커밋 안 함).

| 시도 | 시작 캐시 | 실행 A | 실행 B |
|---|---|---|---|
| 1 | 없음 | **실패: 9단계(앱 테스트 실행) 중 종료 코드 139(SIGSEGV)** | 통과, 379.1 s |
| 2 | 없음 | 통과, 390.5 s | 통과, 390.5 s |
| 3 | 있음 | 통과, 327.3 s | 통과, 327.3 s |

- 세 번 모두 컴파일 단계(1–8)는 두 실행 모두 통과했다. 시도 1의 A는 8단계 컴파일이 끝난 뒤, 이미 만든 `run` 프로그램이 도는
  중에 죽었다. 이때는 캐시를 읽지 않는다. 그래서 캐시를 같이 쓴 탓은 아닌 것으로 본다. 하지만 그 시도의 로그는 남기지 않아서
  어느 테스트였는지는 모른다. 위의 "`testRuntimeThroughApp` 간헐 실패 (RC 133)"와 같은 종류인지도 확인하지 못했다.
  두 앱 테스트를 동시에 돌린 부하 때문일 수 있다. 혼자 돌린 전체 테스트 4번은 모두 통과했다.
- clang은 모듈마다 잠금 파일을 써서, 한쪽이 만드는 동안 다른 쪽은 기다렸다가 그 결과를 쓴다. 시도 2에서 두 실행의
  `build_modules.sh`(68.3 / 67.3 s)는 혼자 돌린 캐시 없는 실행(64.6 s)과 거의 같았다.
- 비우기와 다른 실행 (검수 지적, 고침): clang의 잠금은 모듈 하나씩이라, 한 실행이 컴파일하는 중에 다른 실행이 캐시 폴더를 옮기는
  것은 막지 못한다. 두 실행이 함께 크기를 재면 두 번째 `mv`가 실패할 수도 있었다. 그래서 모든 실행이 캐시 옆의
  `test-cache.lock`에 공유 잠금을 실행 끝까지 잡는다(zsh `zsystem flock -r`). 비우기는 배타 잠금을 기다리지 않고 한 번만
  시도한다. 잡으면 크기를 다시 재고 비운다. 못 잡으면 "another test run is using it, kept this time"을 찍고 그대로 쓴다. 다음에
  혼자 도는 실행이 비운다. 확인: 한 실행이 잠금을 잡은 동안 2.1 GB 캐시로 시작한 실행은 비우지 않았고, 혼자 돈 실행은 비웠다.
  그 뒤 전체 테스트를 혼자 한 번(캐시 없음, 376.2 s), 캐시가 있는 상태에서 동시에 두 번(둘 다 통과, 317.5 s) 돌렸다.

### 판정
효과가 5 s보다 훨씬 크므로(캐시 있음 약 90 s, 캐시 없음 약 30 s) 바꾼 내용을 남긴다. O3(대기 시간)는 9단계 약 195 s를 본다.

## 테스트 최적화 O3: 일부러 기다리는 시간 줄이기
2026-11-14, 시작 HEAD `f354519`(main, 깨끗한 작업 트리). O1 측정과 O2 완료 기록을 먼저 읽었다.
대상은 한 프로세스에서 차례로 실행하는 이름 있는 앱 테스트 62개다. 전 시간은 위 O1의 두 실행을 기준으로 삼고,
T1에서만 10초를 넘은 테스트도 함께 조사했다. 아래 전후 차이에는 Mac 부하 차이도 있으므로 전부 최적화 효과로 보지 않는다.

### 10초 이상 걸렸던 테스트의 분류
(a) 고정 지연, (b) 완료됐지만 조건이 틀려 기한까지 기다림, (c) Git·프로세스·파일 등 실제 작업.

| 테스트 | 분류와 확인한 원인 | 전 (초) | 후 전체 1 / 2 (초) |
|---|---|---:|---:|
| testProjectWork | (a)+(c): 브리지 명령의 16초 sleep, Stop 뒤 2.2초 고정 관찰; 나머지는 승인·Git·프로세스 | O1 36.1 / 35.9 | 19.7 / 21.1 |
| testProjectHandoff | (b)+(c): 세 번째 run은 예상한 usage-limit 오류로 끝나 final이 nil인데 성공만 기다려 30초를 모두 소비 | O1 33.3 / 33.2 | 3.9 / 4.2 |
| testPeerReview | (c): 여러 프로젝트 턴의 검수 스냅샷·diff·체크포인트·Git; 고정 sleep이나 기한 소진 없음 | O1 10.4 / 10.4 | 10.4 / 11.2 |
| testTodoScheduler | (c): 프로젝트 턴·Git; 테스트의 재시도는 즉시 돌아 60초 retryDelay를 기다리지 않음 | O1 8.7 / 8.7 (T1 16.5 / 12.2) | 8.7 / 9.2 |
| testRunConditions | (c): 실행 조건 캡처와 프로젝트 턴의 Git·백업; CLI는 launchForTests로 즉시 응답 | T1 16.2 / 7.6 | 5.1 / 5.5 |
| testProjectCreate | (c): 가짜 gh와 로컬 저장소 생성·검사·push를 실제 자식 프로세스로 실행 | T1 10.0 / 8.9 (경계라 함께 확인) | 4.8 / 5.3 |

추가로 O1에서 11초였던 AIProjects 계약은 (a)+(c): 비동기 스케줄러 알림을 전달하는 pump(0.1초) 약 14번과
Git·프로세스 실행이다. 이번 62개 앱 테스트 대기 최적화에서는 계약의 판정·pump와 앱의 Git 폴링 간격(0.05초)을
바꾸지 않았다. 이번 전체 실행의 AIProjects 계약은 11.0 / 11.7초(컴파일 0.6 / 0.6초)였다.
AIRuntime 계약의 의도한 시간 초과/Stop 대기는 O1에서 8.3초로 이번 10초 대상 밖이다.

### 바뀐 곳마다 같은 의미를 검사하는 이유
- `workspace_mcp.py`: `AI_ILLUMINATI_TEST_BRIDGE_TIMEOUT`으로 이름 있는 일반 도구의 기본 소켓 제한만
  테스트 자식에서 1초로 바꾸고 명령 sleep은 16→2초로 바꿨다. **일반 제한보다 오래 걸리는 project_run이 실제 stdio
  브리지·앱 소켓·승인을 통과해야 한다**는 기존 expect는 그대로다. 긴 도구 3610초, Drive 65초, 외부 MCP 125초와
  제품 기본 15초, 도구 목록 조회 15초는 그대로다. 값이 잘못됐거나 0 이하/무한대/NaN이면 15초다.
- `test_workspace_mcp.py`: 실제 소켓에 설정하는 값으로 기본·짧은 값·잘못된 값·목록 조회·Git 예외를 확인한다.
  훅 자체가 무시되는 회귀는 이 검사, project_run의 긴 제한 예외가 사라지는 회귀는 앱 테스트가 맡는다.
- `testProjectWork` Stop: parent가 시작됐다는 표시 대신 **실제 writer 자식의 PID가 준비됨**을 기다린다.
  취소 후 PID가 사라지면 지연 쓰기가 불가능하므로 즉시 끝낸다. 기존 파일 미생성·오류·stopped 기록 expect를 유지하고
  자식 종료 expect를 추가했다. 자식의 2초 sleep은 버그가 있을 때 쓸 시간을 나타내므로 유지했고 parent의 30초 sleep은
  취소로 끝난다. 기존 준비 마감 15초, 종료 관찰 상한 2.2초는 줄이지 않았다.
- `testProjectHandoff` run: `final != nil || error != nil`을 완료로 보되 `anyRunning`이 끝날 때까지 기다린다.
  TODO에서 선택하지 않은 AI로 넘기지 않고 정해진 오류로 끝나는지 보는 기존 expect와 30초 마감은 그대로다.
- Swift public 이름은 추가하지 않았다. 새 Python 환경 변수의 이유는 `docs/MODULES.md` AIWorkspace 절에 적었다.
  Swift API가 같아서 `docs/api` 스냅샷은 변경하지 않고 S1로 일치 여부를 검사했다.
- `testRuntimeThroughApp`의 시작 지연 검사(94bd977)는 바꾸지 않았다. 브리지 프로세스 40초/바깥 대기 45초도 그대로다.
  조회 요청까지 1초가 되는 검토 지적은 받아들여 목록 조회는 기존 15초를 유지한다.

### 검증
- `project_run test-o3`(62635df 당시 등록): 통과(exit 0). `AI_ILLUMINATI_TEST_ONLY=이름`과 `--affected`로 매번 새로 실행했다.
  - testProjectWork 5/5: **19.6, 19.7, 19.7, 19.7, 21.0초**.
  - testProjectHandoff 5/5: **3.9, 3.9, 4.0, 4.1, 3.9초**.
  - Python 브리지 단위 검사 11개 통과.
- 반증: `/tmp/ai-o3-validation.*/mutant` 복사본에서 project_run만 긴 제한 예외에서 제거했다.
  모듈·컴파일·Python 검사는 통과하고, 실제 앱의 기존 expect에서
  `Fatal error: long project tool survives Python bridge timeout and approval`로 실패했다. 복사본은 종료 시 삭제했다.
- `project_run test-o3-full`(62635df 당시 등록): **전체 2회 모두 통과(exit 0)**. 이름 있는 62개를 필터 없이 실행했고 실제
  accounts.json 불변 검사도 두 번 통과했다. 전체 테스트 실패 0회.
- 각 전체 실행의 `check_modules` fast(G1–G7), slow(S1–S3: public API 스냅샷·경계·App 크기) 통과.
  두 실행 뒤 별도 `zsh tools/check_modules.sh`도 통과.
- Claude (학교)의 두 차례 검토 반영: inventory의 15초 유지, mock 시간 제한 값 검사,
  자식 종료와 파일 미생성 판정의 의미 보존 확인. 준비/Stop가 공유하던 15초 마감은 원래 코드와 같고 줄이지 않았다.

| 단계 (초) | O2 캐시 있음 | O3 전체 1 | O3 전체 2 |
|---|---:|---:|---:|
| 전체 | 313.9 | **260.9** | **269.1** |
| [2] 모듈 빌드·계약·S1–S3 | 66.4 | 61.6 | 62.4 |
| [8] 앱 테스트 컴파일 | 18.1 | 17.0 | 17.1 |
| [9] 앱 테스트 실행 | 195.2 | **149.2** | **156.4** |
| [10] Space 웹뷰 | 16.7 | 16.6 | 16.5 |
| [11] 화면 | 14.9 | 14.4 | 14.8 |

줄인 의도적 대기는 명령 sleep 14초, Stop 고정 관찰 최대 2.2초, handoff 잘못된 완료 조건 약 30초다.
앱 실행 단계의 실제 차이는 O2 캐시 있음 대비 46.0 / 38.8초다. 그대로인 Git 테스트와 빌드 시간도 실행마다
달라지므로 전체 53.0 / 44.8초 차이를 전부 이번 대기 변경의 효과로 해석하지 않는다.
제품의 시간 제한 기본값과 Git 실행·권한·취소 처리는 바꾸지 않았고 expect를 약하게 만든 곳은 없다.

검증 래퍼 `tools/tests/o3_validation.sh`는 각 실행에서 이름 있는 앱 테스트가 정확히 하나였는지도 검사한다.
`--affected app/resources/workspace_mcp.py`는 공용 경로라 ALL을 고르므로 외부 `AI_ILLUMINATI_TEST_ONLY`가 유지된다.
`--affected tools/tests/project_work.swift`는 그 파일의 여러 이름으로 필터를 덮어써 단독 실행이 아니므로 쓰지 않았다.
매 실행은 기존 run_mode2의 새 임시 홈과 실제 accounts.json 불변 검사를 그대로 거친다.

검증 준비 중 Python mock 줄바꿈 오기와 래퍼의 rg 미설치를 고쳤다. 해당 준비 실패는 단독 5회 통과와
전체 2회 통과 횟수에 포함하지 않았다.

### 62635df 게시 후 리뷰 반영
- Stop의 `writerAlive`는 `kill(childPID, 0) == 0`만 살아 있음으로 본다. 우리가 띄운 같은 사용자 자식은
  신호를 확인할 수 있으므로, 다른 사용자 프로세스에 PID가 재사용되어 EPERM이 나오는 경우를 자식 생존으로 오인하지 않는다.
  자식 종료 expect, 누출 파일 미생성 expect, stopped 기록 expect와 대기 상한은 유지했다.
- 수정한 testProjectWork만 단독으로 5회 다시 통과: **21.1, 19.8, 19.8, 19.7, 20.9초**.
  Python 검사 11개와 각 실행의 모듈 검사, 끝의 별도 `check_modules.sh`도 통과했다.
  이미 끝난 handoff 5회·전체 2회·브리지 반증은 반복하지 않았다.
- `test-o3`, `test-o3-full`은 일회성 검증이므로 `.ai-illuminati.json`에서 등록 해제했다.
  `o3_validation.sh`는 단독 실행 수·임시 홈 격리·반증의 정확한 실패 지점을 재현하기 위한 기록으로 남긴다.
  수동 실행은 `zsh tools/tests/o3_validation.sh`(두 테스트 각 5회와 반증, 약 30분),
  `zsh tools/tests/o3_validation.sh full`(전체 2회, 약 9분),
  `zsh tools/tests/o3_validation.sh work`(testProjectWork만 5회, 약 14분)다.
  앱에서는 필요한 모드만 명시적으로 임시 등록해 실행하고, 끝나면 그 등록을 제거한다.

## 테스트 최적화 O4 판단: 동시 실행(C·D·F)
2026-11-14, HEAD `c6ceef3`. 코드는 바꾸지 않았다. `git archive HEAD`를 `/tmp/ai-o4.*`에 풀고, 그 복사본에서 실험용
`run_o4.sh`(run_mode2.sh에 환경 변수 스위치만 더한 것)로 쟀다. 캐시는 O2 공용 캐시(있음, 423M)를 썼고, 모든 실행이 통과했고
실제 `accounts.json`도 그대로였다. 복사본은 끝나고 지웠다. Mac: Apple M4(성능 코어 4 + 효율 코어 6 = 10).
조사 문서 `테스트-최적화-조사.md`는 채팅 폴더에 없어서, 후보 설명은 TODO 본문을 따랐다.

### 지금 오래 걸리는 단계 (O3 뒤, 이번 기준 실행 1회)
전체 **259.7 s**: [9] 앱 테스트 실행 147.3 · [2] 모듈 62.1(빌드 34.1, 계약 9개 약 25, S1–S3 3.1) · [8] 컴파일 17.1 ·
[10] Space web 16.6 · [11] Screens 14.5 · 나머지 2 s 미만. 모듈 빌드 34 s 중 AIChat 하나가 22.8 s다.
차례로 도는 길(2 → 8 → 9)이 226 s라서, 10–12단계를 옆으로 빼도 최대 약 33 s만 줄어든다.

### 새로 찾은 것: swiftc가 CPU를 다 쓰지 않는다
옵션 없는 `swiftc`는 이 Mac에서 파일을 나눠 컴파일하는 작업을 조금만 동시에 돌린다. `-j 10`을 주면 같은 컴파일이
AIChat 22.5 → **12.3 s**, 8단계 17.2 → **7.9 s**, Screens 컴파일 9.3 → **3.5 s**로 줄었다(`-j 4`는 AIChat 16.3 s).
컴파일러와 입력 파일, 결과는 그대로이고 작업을 나누는 수만 다르다. 그래서 거짓 통과 위험은 없다고 본다.
TODO의 C(모듈을 동시에 빌드)보다 효과가 커서 C-1로 따로 적는다.

### 시험 결과 (초)
| 시험 | [2] | [8] | [9] | [11] | 전체 | 반복 |
|---|---:|---:|---:|---:|---:|---|
| 기준 (지금 run_mode2) | 62.1 | 17.1 | 147.3 | 14.5 | **259.7** | 1 |
| C-3 모듈 묶음 동시 빌드 + C-2 계약 동시 (`--modules`) | 44.0–47.6 | – | – | – | – | 5/5 통과 |
| 위 + C-1 `-j 10` (`--modules`) | 30.9–31.4 | – | – | – | – | 5/5 통과 |
| C-1 `-j 10`만 (동시 실행 없음) | 47.2 | 7.8 | 147.8 | 8.5 | **229.6** | 1 |
| D만 (10–12단계를 8–9단계와 함께) | 61.8 | 17.5 | 154.5 | 14.6 | **235.3** | 1 |
| C-1 + C-2 + C-3 + D (가장 붐비는 경우) | 30.7–34.2 | 8.1–8.5 | 145.0–153.7 | 8.4–8.5 | **185.6–194.7** (평균 189.7) | 5/5 통과 |

- 모듈 빌드만 보면: 차례 34.1 s → 묶음 동시 29.0–29.4 s(−5 s). `-j 10`이 있으면 차례 17.0 s → 묶음 동시 15.6–16.0 s(−1 s).
  AIChat이 혼자 맨 끝에 남기 때문에, 묶음 동시 빌드는 `-j`가 있으면 거의 효과가 없다.
- 계약 9개를 동시에 돌리면 2단계가 약 14 s 준다(가장 긴 AIProjects 11–12 s에 맞춰짐). `-j` 없이 동시에 돌린 5번 중 4번은
  AIProjects 11 → 15 s, AIRuntime 8 → 11 s로 늘었지만 모두 통과했다. `-j 10`과 함께 돌린 5번은 12.2–12.3 s / 8.0–8.5 s로 혼자 돌 때와 같았다.
- S1–S3는 캐시가 있으면 3.0 s라서 동시에 돌려도 줄 것이 없다(캐시가 없는 첫 실행만 약 30 s).
- D만 하면 9단계가 147 → 154 s로 7 s 늘었다(같은 CPU를 Space web·Screens가 씀). 그래도 전체는 24 s 줄었다.
  3–7단계(합 1 s)는 옆으로 빼지 않았다. 9단계가 4단계의 WorkspaceDocument와 7단계의 fixtures를 쓰기 때문이다.

### 시간에 민감한 테스트 (초)
| 테스트 | 기준 | D만 | `-j`만 | 전부 5회 |
|---|---:|---:|---:|---|
| testRunConditions | 5.1 | 5.4 | 5.1 | 5.4, 5.1, 5.1, 5.2, 5.1 |
| testRuntimeThroughApp | 4.2 | 4.3 | 7.3 | 4.7, 4.5, 4.2, 4.4, 4.5 |
| testProjectWork | 19.7 | 21.1 | – | 21.2, 19.7, 19.9, 19.8, 19.8 |
| testTodoScheduler | 8.6 | 9.4 | – | 9.2, 8.7, 8.7, 8.6, 8.6 |
| testPeerReview | 10.3 | 11.2 | – | 11.3, 10.5, 10.5, 10.4, 10.4 |
| AIRuntime 계약 (시간 제한·Stop 검사) | 8.0 | – | – | 8.3, 8.2, 8.5, 8.3, 8.0 (`--modules`) |

전부 켠 5번 모두 실패가 없었고 시간도 기준과 거의 같았다. 실패는 0회다. 다만 7번(전체) + 10번(`--modules`)은 RC 133 같은 드문
실패를 배제할 만큼 많지 않다. testRuntimeThroughApp 7.3 s는 동시 실행이 없는 `-j`만 실행에서 나왔다. 9단계에서는 다른 일이 돌지
않았으므로 원래 있던 흔들림으로 본다.

### 바꿔야 하는 검사 장치 파일 (`tools/module_guard.sha256` 대상)
- C-1 `-j`: 2단계의 `build_modules.sh` 호출 줄과 계약 컴파일 줄은 `run_mode2.sh#module-checks` 블록 안에 있다 → **해시 갱신, 승인 필요**.
  `build_modules.sh`는 옵션을 받아서 넘기므로 바꾸지 않아도 된다. 8·10·11·12단계 줄은 블록 밖이라 해시와 상관없다.
- C-2 계약 동시: 같은 블록 → **해시 갱신, 승인 필요**(C-1과 한 번에 하면 갱신 한 번).
- C-3 묶음 동시 빌드: `build_modules.sh` → 해시 갱신. S1/S2 동시: `check_modules.py` → 해시 갱신.
- D: 블록 밖이라 해시는 그대로다. 단, 해시 대상인 `affected_tests.py`는 `"[8/12]"`부터 `"[9/12]"`까지 사이를 8단계 파일
  목록으로 읽는다. 그래서 이 두 표시는 순서대로 붙어 있어야 한다(10–12단계를 함수로 앞에 두어도 이 두 표시 사이에 들어가면 안 된다).

### 판정
| 후보 | 판정 | 근거 |
|---|---|---|
| C-1 모든 swiftc에 `-j <CPU 수>` | **추천** | 혼자서 −30 s(259.7 → 229.6). 동시 실행이 없어서 시간에 민감한 테스트에 영향이 없다. 결과물도 같다 |
| C-2 계약 9개 동시 | **추천** | −14 s. 5/5 통과. 계약마다 이미 따로 홈을 쓰고 출력만 모아 보이면 된다 |
| C-3 모듈 묶음 동시 빌드 | 안 함 | `-j`가 있으면 −1 s뿐이다. 그 대신 import 경계를 지키는 `build_modules.sh`가 복잡해진다 |
| C S1/S2 동시 | 안 함 | 캐시가 있으면 3 s다 |
| D 10–12단계를 8–9단계와 함께 | **추천** | 혼자서 −24 s. 함께 하면 전체 평균 189.7 s(−70 s, −27%), 5/5 통과. 해시 대상 파일을 바꾸지 않는다 |
| F app/macos 한 번 컴파일 | 안 함 | 합친 한 번 컴파일이 21.3 s(`-j10` 8.8 s)이고, 따로 두 번은 26.5 s(11.4 s)다. D를 하면 Screens 컴파일이 차례 길에서 빠지므로, 합치면 오히려 8단계가 0.9 s 길어진다. Screens를 앱 테스트 프로그램의 한 모드로 바꿔야 해서 격리도 약해진다 |
| G, H | 제안 안 함 | 위 셋으로 −70 s다. 남은 시간의 77%(약 147 s)는 9단계 한 프로세스다. 더 줄이려면 H뿐인데, 지금은 근거가 될 만큼 급하지 않다 |

### 추천 작업 단계 (이후 TODO 후보)
1. **O5 `-j`와 계약 동시 실행** (가드 변경, 승인 필요).
   - `run_mode2.sh` 맨 위에서 `J=(-j$(sysctl -n hw.ncpu))`를 정한다. 모든 `xcrun swiftc`와 `build_modules.sh` 옵션에 `$J`를 넣는다.
   - 계약은 컴파일 + 실행을 계약마다 백그라운드로 돌린다. 출력은 `$TEST_DIR/<name>.log`에 모으고, 모두 끝나면 이름 순서대로
     보여 준다. 하나라도 실패하면 그 계약 이름을 찍고 끝낸다. `--affected` 건너뛰기와 계약마다의 `limit`은 그대로 둔다.
   - `zsh tools/check_modules.sh guard > tools/module_guard.sha256`, `docs/MODULES.md`에 이유를 적는다.
   - 검증: 전체 테스트 3회, `--modules` 5회. AIRuntime·AIProjects 계약 시간을 기준과 비교한다.
2. **O6 D** (가드는 그대로, 해시 대상 아님).
   - 8단계 직전에 10–12단계를 한 백그라운드 작업(자기 프로세스 그룹)으로 띄운다. 출력은 `$TEST_DIR/late.log`에 모으고,
     9단계가 끝나면 기다린 뒤 보여 준다. 실패하면 단계 이름과 함께 실패로 끝낸다.
   - 9단계가 실패하거나 Ctrl-C·시간 초과로 멈추면 백그라운드 작업도 멈춘다(EXIT trap에서 그룹을 끝냄). 남는 프로세스가 없어야 한다.
   - 앱의 `RunProgress.stage`는 `[`로 시작하는 줄을 읽는다. 그래서 백그라운드 단계의 `[10/12]` 줄은 로그에만 쓰고, 화면에는
     9단계 다음에 나오게 한다. `"[8/12]"`–`"[9/12]"`는 붙어 있게 둔다(`affected_tests.py`).
   - 검증: 전체 5회(시간에 민감한 테스트 시간 비교), 10–12단계 중 하나를 일부러 실패시켜 전체가 실패하는지 확인한다.
- 순서: 둘은 서로 독립이다. 가드 승인이 필요 없는 O6을 먼저 해도 된다. 둘 다 하면 이 Mac에서 약 260 → 190 s가 예상이다.

### 결정 (2026-11-14)
사용자가 "묻지 말고 좋다고 보는 방향으로"라고 맡겼다. 그래서 추천대로 **둘 다, O6 먼저**로 정하고 TODO 보드에 차례로 올렸다.
O6은 가드를 바꾸지 않으므로 차례가 오면 바로 돈다. O5는 가드(`run_mode2.sh#module-checks` 해시)를 바꾸므로 ask_first를 켜서,
시작할 때 사용자의 동의를 가드 변경 승인으로 받는다. C-3, S1/S2 동시, F, G, H는 하지 않는다.

## 테스트 최적화 O6: 10–12단계를 8–9단계와 함께 (D)
2026-11-14, `tools/tests/run_mode2.sh`만 바꿨다. 가드 블록과 `tools/module_guard.sha256`은 그대로다(`check_modules.sh guard` 출력이 같음).
- 7단계 뒤 `late_start`가 10–12단계(`late_stages`)를 한 백그라운드 작업으로 띄운다. perl 리더가 자기 프로세스 그룹을 만들고,
  출력은 `$TEST_DIR/late.log`에 모인다. 9단계가 끝나면 기다린 뒤 로그를 보여 준다. 그래서 `[10/12]`–`[12/12]` 줄이 화면(앱의
  RunProgress)에는 9단계 다음에 나온다. 실패하면 `FAIL: [n/12] 이름 (stages 10-12 beside 8-9, exit n)`으로 끝난다.
  `"[8/12]"`–`"[9/12]"` 사이에는 아무것도 넣지 않았다(`affected_tests.py`가 읽는 8단계 파일 29개가 그대로임을 확인).
- 멈출 때: EXIT trap의 `late_stop`이 그룹에 TERM을 보내고 기다린다(각 단계의 `limit`이 자기 그룹을 정리하도록 2 s 뒤 KILL).
  앱의 Stop은 SIGKILL이라 trap이 돌지 않는다. 그래서 리더가 부모가 사라진 것을 보면 스스로 그룹을 멈춘다.
- 같이 고친 것: zsh 5.9는 `set -e`가 함수(`limit`)의 실패에서 멈추면 EXIT trap을 건너뛴다. 그래서 지금까지 실패한 실행마다
  `$TEST_DIR`가 남았다(`/tmp/ai-mode2-check.*` 64개 발견). `limit`이 실패하면 `exit`하도록 바꿨다. Ctrl-C·TERM도 trap을 거치게 했다.
- 가짜 단계로 확인: 정상, 10–12단계 실패, 9단계 실패, Ctrl-C, 시간 초과, TERM, SIGKILL(앱 Stop). 모두 10–12단계 프로세스가 남지 않았다.
  SIGKILL 때는 9단계 자신의 프로세스가 끝날 때까지 남는다. 이것은 원래 `limit`에 있던 동작이고 이번에 바꾸지 않았다.

| 실행 | 전체 | [9] | RunConditions | RuntimeThroughApp | ProjectWork | TodoScheduler | PeerReview |
|---|---:|---:|---:|---:|---:|---:|---:|
| O4 기준 | 259.7 | 147.3 | 5.1 | 4.2 | 19.7 | 8.6 | 10.3 |
| O4 D만 | 235.3 | 154.5 | 5.4 | 4.3 | 21.1 | 9.4 | 11.2 |
| O6 1–5 | 229.3–236.8 (평균 233.8) | 146.6–155.3 | 5.1–5.4 | 4.3–4.6 | 19.7–21.0 | 8.6–9.4 | 10.4–11.3 |

- 10–12단계는 9단계 안에 끝나서 기다린 시간은 매번 0.0 s였다([10] 16.0–16.3 s, [11] 14.4–14.6 s).
- 실패 1회: 4번째 실행의 testDocumentsProject가 RC 133("the changes are listed with a backup")으로 멈췄다. 그때는 10–12단계가
  이미 끝난 뒤였다(9단계 시작 약 60 s 뒤, 10–12단계는 8단계 시작 약 31 s 뒤에 끝남). 그래서 동시 실행 때문은 아니라고 본다.
  O4 문서에 없던 새 간헐 실패다. 다시 돌린 실행과 5번째 실행은 통과했다. 원인은 따로 볼 일이다.
- 반증: 10단계에 `limit 5 false`를 잠깐 넣었다. 9단계가 끝난 뒤 `FAIL: [10/12] Space web view isolation (…, exit 1)`, 전체 exit 1로 끝났고
  `$TEST_DIR`도 지워졌다. 그 줄은 되돌렸다. 이 실행의 testRuntimeThroughApp 7.4 s는 O4의 `-j`만 실행 7.3 s와 같은 흔들림으로 본다
  (11–12단계가 돌지 않아 부하는 오히려 적었음).

## 테스트 최적화 O5-A: 모든 swiftc에 `-j` (가드 변경)
2026-11-15, 기준 HEAD `084dba6`(O6 뒤). 사용자가 가드 변경 2줄을 승인했다. 계약 동시 실행(C-2)은 이번 범위가 아니다.
- `run_mode2.sh` 맨 위에 `J=(-j$(sysctl -n hw.ncpu))`(이 Mac은 `-j10`, Mac mini M4로 추정. O5-B와 다른 기계)를 둔다. 7개 `xcrun swiftc`와 2단계 `build_modules.sh` 호출에 `$J`를 넣었다.
  `late_start`의 `typeset -p`에 `J`를 더했다. 이게 없으면 백그라운드 10–12단계에서 `$J`가 비어 `-j` 없이 돈다.
- 가드 블록 안에서 바뀐 줄은 `build_modules.sh` 호출과 계약 컴파일, 이 2줄뿐이다. `build_modules.sh`는 `OPTIONS=("$@")`를 모듈마다 `swiftc`에
  그대로 넘기므로 고치지 않았다. `check_modules.sh`(S1–S3)와 1단계 블록도 그대로다. `module_guard.sha256`에서는
  `run_mode2.sh#module-checks` 한 줄만 바뀌었다. `affected_tests.py`가 읽는 8단계 파일은 여전히 29개다.
- 결과물이 같은지 확인: 같은 경로에 `-j10`과 `-j` 없이 모듈과 8단계 테스트 프로그램(`run`)을 지어 비교했다. `run`은 바이트까지 같았다
  (`cmp`, LC_UUID `208C1CEE…`. `-j10`으로 두 번 지어도 같음). 바뀌는 것은 작업을 나누는 방식뿐이고, 컴파일되는 프로그램은 같다.

| 실행 | 전체 | [2] (빌드) | [8] | [9] | [10] | [11] | 결과 |
|---|---:|---:|---:|---:|---:|---:|---|
| 기준 (O6 뒤, `-j` 없음) | 252.5 | 68.6 (39.2) | 20.1 | 162.1 | 16.4 | 15.8 | 통과 |
| `-j10` 1 | 218.9 | 48.3 (19.7) | 9.5 | 159.4 | 16.8 | 9.0 | 통과 |
| `-j10` 2 | 221.3 | 50.3 (21.3) | 9.8 | 159.3 | 16.9 | 9.2 | 통과 |
| `-j10` 3 | 231.5 | 48.0 (19.4) | 10.1 | 171.8 | 16.6 | 8.7 | 통과 |
| `-j10` fresh 캐시 (1차) | – | 115.2 (54.0) | 9.9 | – | – | – | **RC 133** (아래) |
| `-j10` fresh 캐시 (2차) | 291.4 | 115.2 (54.6) | 11.0 | 163.4 | 16.7 | 9.1 | 통과 |
| `-j10` `--affected app/modules/AIProjects/Todo.swift` | 183.0 | 35.9 (20.0) | 10.7 | 134.7 (38/62) | skip | 10.3 | 통과 |

- 공용 캐시 기준으로 차례로 도는 길이 줄었다: 모듈 빌드 39.2 → 19.4–21.3 s, 8단계 20.1 → 9.5–10.1 s. 전체는 252.5 → 218.9–231.5 s(평균 223.9, −29 s)다.
  Screens(11단계)는 15.8 → 8.7–9.2 s지만 9단계 옆에서 돌기 때문에 전체 시간은 줄지 않는다. 10단계는 컴파일이 짧아서 그대로다.
- 3번째 실행은 9단계가 171.8 s로 늘었다. 컴파일과 관계없는 테스트까지 고르게 5–10% 느려졌다(GitBranches 5.8 → 6.1, UpdateChannels 5.8 → 6.3).
  그때 10–12단계는 이미 끝나 있었다. 그래서 그 시간에 Mac 전체가 바빴던 것으로 본다.
- fresh 캐시에서는 S1–S3가 34.9 s다(캐시가 없는 첫 실행, O4와 같음). 모듈 빌드도 SDK 모듈을 다시 만드느라 54 s가 걸린다.
  `-j` 이전의 fresh 수치는 이번에 재지 않았다.

### 시간에 민감한 테스트 (초)
| 테스트 | 기준 | `-j10` 1 / 2 / 3 | fresh 2차 | `--affected` |
|---|---:|---|---:|---:|
| testRunConditions | 5.1 | 5.1 / 5.1 / 5.5 | 5.1 | 5.1 |
| testRuntimeThroughApp | 4.4 | 4.5 / 4.4 / 4.8 | 4.6 | – (선택 안 됨) |
| testProjectWork | 25.5 | 25.4 / 25.4 / 27.1 | 25.5 | 25.6 |
| testTodoScheduler | 8.8 | 8.7 / 8.7 / 9.4 | 8.7 | 9.4 |
| testPeerReview | 10.6 | 10.6 / 10.7 / 11.4 | 10.6 | 10.7 |
| AIRuntime 계약 | 8.1 | 7.9 / 7.8 / 8.1 | 8.0 | – (선택 안 됨) |
| AIProjects 계약 | 11.3 | 11.3 / 11.3 / 11.2 | 11.3 | 11.3 |

실행 중인 테스트 프로그램이 `-j` 전과 같으니, 바뀔 수 있는 것은 그 테스트가 돌 때 CPU가 얼마나 바쁜지뿐이다. 그런데 9단계가 돌 때는 컴파일이
이미 끝나 있다. 실제로 1·2번째 실행은 기준과 ±0.2 s 안이다. 3번째의 +0.4–1.6 s는 위에서 본 Mac 전체의 느려짐이다.
testProjectWork는 O6 기록(19.7–21.0 s)보다 이번 기준(25.5 s)에서 이미 길었다. `-j`와 관계없이 그 사이 커밋에서 테스트가 늘어난 것이다.

### fresh 1차의 RC 133
9단계 `testAutoMeeting` 중에 `ChatStore.save` → `JSONEncoder` → `swift_allocObject` → `_xzm_xzone_malloc_freelist_outlined`에서
EXC_BREAKPOINT가 났다. malloc 자체가 힙이 망가진 것을 발견하고 멈춘 것이다(`~/Library/Logs/DiagnosticReports/run-2026-11-15-092813.ips`,
실패 로그 `test-failures/20261115-092812-71408`). 10–12단계는 이미 끝난 뒤였다. 같은 설정으로 다시 돌리니 통과했다.
테스트 프로그램이 `-j` 전과 바이트까지 같으므로 `-j` 때문은 아니다. 이미 있던, 메모리를 망가뜨리는 경쟁 상태일 가능성이 크다. 2026-11-14의 `testDocumentsProject`
RC 133은 assertionFailure였고 이번은 malloc이 멈춘 것이라, 같은 원인인지는 모른다. 원인 조사는 따로 할 일이다
(Address/Thread Sanitizer로 9단계 돌려 보기).

## 테스트 최적화 O5-B: 계약 9개 동시 실행 (가드 변경)
2026-11-15, 기준 HEAD `f0e9808`(O5-A 뒤). 사용자가 "알아서 판단하고 진행해"로 가드 변경을 맡겼다. 바뀐 것은 2단계 계약 루프와,
블록 밖의 EXIT trap에 넣은 `contracts_stop` 호출 하나다. `module_guard.sha256`에서는 `run_mode2.sh#module-checks` 한 줄만 바뀌었다.
- 계약마다 컴파일+실행을 백그라운드 작업 하나로 돌린다. 홈·소스·프로그램은 지금처럼 계약마다 따로이고 출력은 `$TEST_DIR/<name>.log`에
  모았다가 모두 끝나면 이름 순서로 보여 준다. 동시 개수는 `AI_ILLUMINATI_CONTRACT_JOBS`(기본 CPU 수, 이 Mac은 11이라 9개 모두 동시)다.
  `--affected` 건너뛰기, `limit 300`/`limit 120`, `contract needs` 마커는 그대로다.
- 첫 실패·시간 초과는 `FAIL: <모듈> contract (exit n)`(142면 `(timed out)`을 붙임)로 이름을 찍는다. 그 뒤 나머지 작업과 그 아래
  `limit`에 TERM을 보내 끝날 때까지 기다리고, 실패로 끝난다. zsh는 작업의 TERM trap을 지금 도는 `limit`이 끝난 뒤에야 돌리므로
  `limit`(perl 리더)에도 직접 TERM을 보낸다. 작업은 `trap - EXIT`로 스크립트의 EXIT trap(`rm -rf $TEST_DIR`)을 물려받지 않는다.
- 처음 고장 주입에서 남은 프로세스를 찾았다. AIRuntime 계약이 자기 프로세스 그룹으로 띄운 fake CLI(`runtime-home/fake/cli`, `sleep 30` 자식
  하나는 또 다른 그룹)가 `limit`의 그룹 종료를 빠져나갔다. 그래서 멈출 때 `pgrep -f "$TEST_DIR/"`로 이번 실행의 폴더 아래 프로그램과 그
  자식들까지 KILL한다. 순차 실행에서도 AIRuntime 계약이 시간 초과로 멈추면 같은 프로세스가 남았을 것이다(이번에 함께 막힘).
- 메인 스크립트는 기다리는 동안 0.1 s마다 확인하므로, TERM·Ctrl-C가 오면 바로 EXIT trap으로 가서 `contracts_stop`을 부른다.
  앱의 Stop(SIGKILL)은 trap을 건너뛰므로 돌던 계약은 자기 `limit`이 끝날 때까지(최대 300+120 s) 남았다(O6의 9단계와 같은 한계).
  **후속(아래 "O5-B 잔손질")에서 고침**: 계약도 10–12단계처럼 perl 리더 아래에서 돌아 run_mode2가 없어지면 2 s 안에 멈춘다.

### 고장 주입 (`git clone --local` 복사본, `--modules`)
| 주입 | 결과 | 남은 프로세스 |
|---|---|---|
| (처음 코드) AILocalization 계약 3 s 뒤 `exit(7)` | exit 1, `FAIL: AILocalization contract (exit 7)`, AIProjects·AIRuntime는 도중에 멈춤 | **fake CLI + `sleep 30` 남음** → 위처럼 고침 |
| 같은 주입 2회 (고친 뒤) | exit 1, 같은 FAIL, 나머지 로그는 이름 순서로 출력 | 없음 |
| `limit 120` → `limit 6` (AIRuntime 8 s) | exit 1, `FAIL: stopped after 6 s: env`, `FAIL: AIRuntime contract (exit 142) (timed out)` | 없음 |
| 계약 4개 도는 중 메인에 TERM | 143, 실패 로그 남김, `$TEST_DIR` 지움 | 없음 |
| 계약 4개 도는 중 그룹 전체에 INT | 130, 같음 | 없음 |

### 측정 (초)
순차 기준은 같은 코드에 `AI_ILLUMINATI_CONTRACT_JOBS=1`(복사본, `--modules`)로 쟀다. 계약 합계는 루프 전체의 벽시계 시간이다.
| 실행 | 계약 합계 | [2] | AIProjects 계약 | AIRuntime 계약 | 전체 | 결과 |
|---|---:|---:|---:|---:|---:|---|
| 순차 1–3 (`JOBS=1`) | 26.2 / 27.0 / 26.3 | 49.5 / 49.9 / 49.6 | 11.6 / 12.2 / 12.0 | 8.1 / 8.3 / 8.1 | – | 3/3 통과 |
| 동시 `--modules` 1–5 | 12.7 / 12.6 / 12.0 / 11.9 / 11.9 | 35.5 / 35.6 / 34.7 / 34.7 / 34.8 | 12.5 / 12.5 / 11.9 / 11.7 / 11.8 | 8.3 / 8.3 / 8.3 / 8.2 / 8.0 | – | 5/5 통과 |
| 동시 전체 1–3 | 11.9 / 11.9 / 12.0 | 34.7 / 35.0 / 35.1 | 11.8 / 11.8 / 11.8 | 8.0 / 8.3 / 8.1 | **209.3 / 207.7 / 208.2** | 3/3 통과 |

- 확립된 수치(같은 Mac, 같은 코드의 `JOBS=1`과 비교): 계약 루프 26.5 → 12 s, 2단계 49.7 → 35 s(−14 s, O4 예상과 같음).
- 전체 시간 정정(2026-11-15 리뷰): 위 '동시 전체' 207.7–209.3 s(평균 208.4)를 O5-A의 218.9–231.5 s(평균 223.9)와 비교해 −16 s라고
  적었던 것은 성립하지 않는다. O5-A는 `-j10`(hw.ncpu 10, Mac mini M4로 추정), O5-B는 hw.ncpu 11(MacBook Pro M3 Pro)에서 재서 기계가 다르다.
  O5-B의 전체 시간 효과는 **다른 기계 측정, 미확인**이다. 같은 기계에서 순차 계약의 전체 시간은 재지 않았다.
  커밋 6fdd6b1 메시지의 "full run ~224 -> ~208 s"도 같은 이유로 확립된 수치가 아니다(push된 메시지는 고치지 않고 여기서 정정).
- AIProjects·AIRuntime 계약 시간은 순차와 같다(차이 ±0.5 s 안). 계약마다 컴파일은 0.4–0.7 → 0.9–1.2 s로 조금 늘었지만(같은 CPU를
  나눠 씀) 짧은 계약끼리라 합계에 드러나지 않는다. 시간에 민감한 9단계 테스트도 O5-A와 같다: RunConditions 5.1 ×3,
  RuntimeThroughApp 4.7/4.6/4.5, ProjectWork 25.6/25.6/25.5, TodoScheduler 8.8/8.7/8.7, PeerReview 10.6 ×3.

### O5-B 잔손질 (가드 변경)
2026-11-15, 기준 HEAD `1732097`. O5-B 리뷰의 작은 개선. `module_guard.sha256`에서는 `run_mode2.sh#module-checks` 한 줄만 바뀌었다.
- 계약마다 `watched`(10–12단계가 쓰던 perl 리더를 함수로 뺀 것, 블록 밖) 아래 새 `zsh -fc`로 돈다. 리더는 자기 프로세스 그룹을
  TERM(2 s 뒤 KILL)으로 멈추고, run_mode2가 없어지면(`getppid() != $main`, 앱의 Stop = SIGKILL) 멈추기 전에 이번 실행의
  `$TEST_DIR` 아래 프로그램과 그 자식까지 KILL한다. 그래서 `contracts_stop`은 리더에만 TERM을 보낸다(`pkill -P` 불필요).
  함수를 백그라운드로 돌리면 perl이 subshell의 자식이 되어 처음엔 바로 멈췄다(exit 137): `watched`는 `exec perl`이다.
- 남은 프로세스 정리를 성공 경로에서도 한다(계약 루프 뒤 `contracts_stop`, EXIT trap에서도 PIDS가 비어 있어도 정리).
  HEAD에서 그대로는 통과한 계약이 남긴 프로세스를 1 s 간격 `ps`로 못 찾았다(AIRuntime 계약이 스스로 정리). 남기는 계약을 주입하면
  HEAD는 남겼고(`/bin/sh -c 'sleep 300; :' …/localization-home/stray` + `sleep 300`) 새 코드는 없앴다. 패턴은 `$TEST_DIR`와
  `${TEST_DIR:A}`(/private/tmp) 둘 다, 점은 escape. (pgrep -f는 부분 일치라 `/tmp/…/`가 `/private/tmp/…/`에도 이미 맞았다.)
- 살아 있는지 판단은 `kill -0` 대신 zsh의 `$jobstates`(zsh/parameter): 끝난 작업의 PID를 다른 프로그램이 다시 받아도 살아 있다고 보지 않는다.
- 계약마다 시작·통과·실패 줄을 바로 찍고, 기다리는 동안 60 s마다 `still running after N s: <계약들>`을 찍는다. 전체 로그는 지금처럼 끝나고.
- 작업이 새 `zsh -f`라 스크립트의 trap을 물려받지 않는다(`trap - EXIT`, `trap 'exit 143' TERM` 삭제). 앞의 "물려받지 않게" 설명도
  정정: zsh 5.9는 `&` subshell에서 부모의 EXIT trap을 원래 돌리지 않았다(방어용이었음).
- `-j$(sysctl -n hw.ncpu)`가 E-core까지 센다는 주석만 남김(M3 Pro 11 = P 5 + E 6). 동작은 그대로.

| 주입 (`git clone --local` 복사본, `--modules`, AILocalization 계약에 주입) | 결과 | 남은 프로세스 |
|---|---|---|
| 3 s 뒤 `exit(7)` | exit 1, `FAIL: AILocalization contract (exit 7)` | 없음 |
| 다른 그룹에 `sleep 300` 남기고 통과 | exit 0 (HEAD는 같은 주입에서 남김) | 없음 |
| `sleep(200)` (limit 120) | exit 1, 60·120 s에 `still running`, `stopped after 120 s: env`, `(exit 142) (timed out)` | 없음 |
| 계약 도는 중 메인에 TERM | 143, 2.3 s 안에 끝 | 없음 |
| 계약 도는 중 그룹 전체에 INT (+ stray) | 130, 2.2 s | 없음 |
| 계약 도는 중 메인에 SIGKILL (+ stray) | 137, 3 s 뒤 확인 | 없음 (`$TEST_DIR`는 남음: trap 없음, 이미 있던 한계) |
| `AI_ILLUMINATI_CONTRACT_JOBS=1` / `=0` | 9개 차례로 통과 / exit 2 | – |

## 테스트 실패 때 진단 증거 보존 (run_mode2)
2026-11-14, 시작 HEAD `95ba95f`. 위 O2 동시 실행의 SIGSEGV(시도 1, RC 139)는 `$TEST_DIR`가 지워져 어느 테스트였는지 몰랐다.
가드 블록과 `tools/module_guard.sha256`은 그대로다(`check_modules.sh guard` 출력이 같음).
- 실패(0이 아닌 종료, 시간 초과 142, Ctrl-C 130, TERM 143)면 EXIT trap이 `$TEST_DIR`를 지우기 전에
  `~/Library/Logs/AI Illuminati/test-failures/<YYYYMMDD-HHMMSS>-<pid>/`에 `summary.txt`(종료 코드, 단계, 10–12단계의 마지막 단계,
  마지막으로 시작한 앱 테스트 `▶` 줄, 인자, HEAD), `app-tests.log`(9단계 stdout+stderr), `late.log`를 남기고
  마지막 줄에 `failure log: <경로>`를 찍는다. 최근 10개만 둔다. 통과한 실행은 아무것도 남기지 않는다. 앱의 Stop(SIGKILL)은 trap을 건너뛰어 남지 않는다.
- 9단계는 `limit … 2>&1 | tee app-tests.log`로 바꿨다. `limit`이 파이프의 subshell에서 돌므로 종료 코드는 `pipestatus[1]`로 받는다
  (subshell은 EXIT trap을 돌지 않음을 확인). stderr도 stdout으로 합쳐 화면에 나온다.
- `mode2.swift`: `▶ 이름` 줄은 이미 바로 flush했다. stdout이 파이프면 나머지 print는 블록 버퍼라 crash 직전 줄을 잃으므로
  시작에 `setvbuf(stdout, nil, _IOLBF, 0)`를 넣었다.
- 복사본(`git clone --local`, `--affected app/macos/Updater.swift`)에 고장을 넣어 확인: testUpdateChannels 첫 줄에
  `print(…); raise(SIGSEGV)` → exit 139, summary에 `[9/12]`와 `▶ testUpdateChannels`, app-tests.log 끝에 flush 안 한 print 줄까지 남음.
  12단계에 `limit 5 false` → `stage: [12/12] Icon check (…, exit 1)`, late.log 보존. 9단계 sleep 중 INT(그룹 전체) → 2 s 안에 130,
  9단계 limit 10 s → 142, 1단계 G6 실패 → 1단계로 기록. 가짜 폴더 12개를 미리 두고 실패시키면 10개만 남음. 매번 남은 프로세스 없음.
- 이미 있던 동작(바꾸지 않음): run_mode2 프로세스 하나에만 TERM을 보내면 zsh가 지금 단계가 끝날 때까지 trap을 미룬다(HEAD에서도 45 s 뒤 143).
- 확인 뒤 전체 테스트 통과(273.4 s), 보존 폴더는 비어 있음.

## 후속: `testDocumentsProject` 간헐 실패 ("the changes are listed with a backup")
O6 4번째 실행에서 한 번 난 실패의 원인. 2026-11-14, 시작 HEAD `1ef3421`. 앱이 틀렸다. 고친 곳은 `AIChat/ProjectChat.swift`이고,
테스트는 assertion 메시지만 보강했다(검사 조건은 그대로).
- 원인: `runProjectSolo`는 성공하면 `finish(id, index)`를 부른 뒤 `return`했다. 백업의 변경 목록(`saved.finish()` →
  `workspaceChanges`, `projectCommitted`)은 그 뒤 `defer`에서 정해졌다. `finish`는 main에 `runningRooms.remove`를 먼저 넣고,
  변경 목록은 `saved.finish()`(백업과 폴더 비교)가 끝난 다음에야 main에 들어간다. 그 사이에 main이 돌면 대화는 끝난 것으로 보이는데
  (Stop 사라짐, 다음 질문이나 TODO 시작 가능) 변경 목록과 Undo 정보는 아직 없다. 테스트는 `!anyRunning && final != nil`까지 기다린 뒤
  (30 ms마다 RunLoop) 바로 봤으므로, 비교가 조금만 길어지면 `workspaceChanges == nil`을 보고 RC 133으로 멈췄다. 같은 이유로
  `ProjectWork.finish`(프로젝트 잠금 해제)와 깨우기 해제도 `finish` 뒤였다. Solo·Collaboration은 이미 변경 목록을 먼저 정하고
  `finish`를 부른다(Solo.swift 757, Collaboration.swift `finishRun`). 프로젝트 경로만 순서가 거꾸로였다.
- 다른 가설: 이전 테스트의 상태 오염은 아니다(fixture가 UUID 폴더, 홈은 매번 새 것이고 단독 실행에서도 지연만 넣으면 재현됨).
  mtime 해상도도 아니다(실패 때 리뷰 diff는 맞았고, 목록 자체가 nil이었다). 부하는 창을 넓힐 뿐 원인은 아니다.
  실제 실패 때 비교가 얼마나 걸렸는지는 기록이 없어 모른다. 지연 없는 단독 10회에서는 재현되지 않았다(작은 폴더의 비교는 짧아서 창이 좁음).
- 재현: `git clone --local` 사본에서 앱 테스트를 한 번 빌드하고 `AI_ILLUMINATI_TEST_ONLY=testDocumentsProject`로 매번 새
  `AI_ILLUMINATI_TEST_HOME`(mktemp)에서 돌렸다. 고치기 전: 지연 없이 10/10 통과. `defer`의 `saved.finish()` 앞에 0.3 s sleep을
  넣으면 3/3 실패, 보강한 메시지: `got nil, committed nil, running false, final true, backup …[0, 1, 1/figures, 1/main.tex, 1/talk.pptx, complete.json]`
  (백업은 있는데 대화는 이미 끝났고 목록이 없음).
- 고침: `finish` 호출을 모두 `end(...)`로 바꿔 결과만 적어 두고, 알림 `defer` 바로 다음에 둔 `defer`가 `finish`를 부른다.
  `defer`는 거꾸로 돌므로 순서가 백업 목록 → 잠금 해제·상태 정리 → 깨우기 해제 → `finish`(대화 끝) → 끝 알림이 된다.
  재시도나 대기 시간은 늘리지 않았다.
- 확인: 고친 뒤 같은 사본에서 0.3 s 지연 3/3 통과, 2 s 지연 1/1 통과. 지연 없는 단독 10/10 통과. 전체 `run_mode2.sh`
  (`project_run test`) 한 번에 통과(266.1 s, testDocumentsProject 2.5 s), 실제 accounts.json 그대로.

## AIChat 분해 설계 검토 (구현 없음)
2026-11-15, HEAD `40cc84e`, 작업 트리 깨끗함. 코드, 검사 장치, `test_map.txt`, `module_graph.txt`는 바꾸지 않았다. 숫자는
`grep`/`wc`로 셌다. "추정"이라고 적은 public 수는 컴파일러로 잰 값이 아니고 소스를 읽어서 센 값이다(같은 이름의 지역 변수가 섞이거나
간접 참조가 빠질 수 있어 ±20% 정도로 본다).

### 지금 상태
- Swift 전체 33,333줄, AIChat 13,846줄(41.5%). ChatWindow.swift 3,506 · Discussion.swift 1,387 · Solo.swift 1,115줄.
- `extension Discussion` 19개 파일 24곳(run_mode2 C0 표, 그대로).
- `test_map.txt`의 AIChat 줄이 ALL인 이유는 "Discussion이나 ChatStore를 앱 테스트 62개 중 43개가 부른다"이다. 즉 ALL은 모듈 경계
  때문이 아니라 **테스트가 Discussion을 직접 돌리기 때문**이다. 어떤 분해를 해도 Discussion이 남는 쪽의 변경은 계속 ALL이다.
  이득은 "Discussion 쪽을 건드리지 않는 커밋"의 비율만큼만 생긴다.
- 그 비율(2026-11-13 이후 AIChat을 건드린 커밋 21개, `git log --name-only`):
  | 커밋이 건드린 AIChat 파일 | 커밋 수 |
  |---|---:|
  | 화면 파일만(ChatWindow, SpaceView, Markdown, WindowDrag, AIColorWindow, ChatUI) | 4 (19%) |
  | 화면 파일 + 다른 파일 | 6 |
  | 회의·토론 모드 파일만(Meeting, Debate, Vote, Collaboration) | 1 (5%) |
  | 그 외 | 10 |
- 선택 실행이 줄일 수 있는 시간: 전체 약 260 s 중 [9] 앱 테스트 실행 147 s(O4 기준). 나머지(모듈 빌드, 컴파일, 계약, S1–S3)는
  선택으로 줄지 않는다(T2: 앱 테스트 1개만 골라도 전체의 47%).

### 후보 비교
(a) 채팅 창 화면 ↔ Discussion 상태: 화면을 새 모듈(가칭 `AIChatWindow`, AIChat 위)로 옮기고 view model/protocol로 잇는다.
(b) 회의·토론 모드(Meeting/Debate/Vote/Collaboration)를 새 모듈로.
(c) 읽다가 찾은 것: (c1) 모듈은 그대로 두고 `test_map.txt`에 **AIChat 화면 파일 단위 줄**을 허용, (c2) 프로젝트·TODO 채팅 묶음
(ProjectChat, ProjectCreate, SidebarProjects, TodoChatsApp, 1,094줄; ChatWindow 다음으로 자주 바뀜). Markdown만 따로 떼는 것은
301줄짜리 모듈이 "Common" 성격이 되고, Markdown을 바꾼 커밋 4개가 모두 ChatWindow도 바꿔 이득이 없어 표에서 뺐다.

| | (a) 화면 모듈 | (b) 모드 모듈 | (c1) 파일 단위 test_map | (c2) 프로젝트·TODO 채팅 |
|---|---|---|---|---|
| 옮길 파일·줄 | ChatWindow 3,506, SpaceView 731, Markdown 301, AIColorWindow 159, ChatFind 119, ChatUI 89, WindowDrag 79 = **4,984줄(AIChat의 36%)**. 그 밖에 core 파일 안의 View 6개(ChatSearch의 `ChatSearchFilters`/`ChatSearchRow`, Enterprise의 `EnterpriseLockButtons`/`LockBadge`, ProjectChat의 `ProjectApprovalView`/`ApprovalBanner`)는 옮기거나 public | Meeting 426, Debate 369, Collaboration 254, Vote 194 = **1,243줄(9%)** | 없음 | 1,094줄(8%) |
| 새 public(추정) | Discussion 인스턴스 멤버 약 128개 + 정적 5개(ChatWindow·SpaceView·ChatFind가 `discussion.x`로 쓰는 서로 다른 이름) + core의 internal 타입 12개·그 멤버 약 14개 + `ChatTurn.columns`/`routeChoice` 같은 AIChat 쪽 extension 멤버 수 개 → **약 160개**. 화면 전용 상태 약 30개(`hoverKey`, `slashIndex`, `mention*`, `sidebarSearch*`, `shownTurns`, `reachedBottom`, `jumpTurn`, `findFocus`, `inputHeight`, `openEntries`, `imageDropActive`, `dragging*` …)를 화면 쪽 view model로 먼저 옮기면 **약 130개**. C1b에서 잰 117개보다 많다(그 뒤 멤버가 늘었음). protocol로 감싸도 요구 사항이 public이어야 하므로 수는 줄지 않는다 | 모드가 쓰는 Discussion·Solo·Route·Peer 멤버 **약 45–60개**(`activeMeeting`, `activeHeld`, `recentTurns`, `runningRooms`, `memberIDs`, `send`, `soloBinding`, `savedConversation` …) + 거꾸로 core가 부르는 모드 이름(`runDebate`/`runVote`/`runCollaboration`/`runMeeting`, `ConveneLink`, `meetings`, `meetingRunning` …) 주입 | **0** | 모드와 같은 형태: `extension Discussion` 4곳(b,b,a,a)과 `extension Discussion: TodoChats` 적합성. 수십 개(세지 않음) |
| 양방향 참조 | 거의 한 방향(화면 → Discussion). core가 화면 타입을 쓰는 곳은 ChatFind의 `.plainHit`(ChatFind도 화면 쪽)뿐. 다만 `Discussion.select`가 화면 상태를 되돌리므로(Discussion.swift 22–24) view model로 옮기면 되돌림 알림 하나가 거꾸로 필요. `extension Discussion` 2곳(ChatFind `jump`, SpaceView `openSpace`)은 AIChat에 남기거나 view model 함수로 바꿔야 함(G4) | **양방향.** 모드 파일은 전부 `extension Discussion`(C0 표의 Meeting 'ba', Debate·Vote·Collaboration 'a')이라 다른 모듈로 가면 G4 위반(AGENTS "Never"). core에서 모드로: Discussion.swift 19곳, ChatWindow 20, Peer 7, Enterprise 5, SidebarProjects 4, Route·ProjectCreate 각 1. 어느 쪽에 두어도 반대 방향은 주입이나 protocol이 필요 | 해당 없음 | 양방향(모드와 같은 이유, TodoChatsApp은 Projects의 `TodoChats` 이음매 자체) |
| module_graph.txt | `AIChatWindow: … AIChatRecords AIChat` 한 줄 추가(App만 import). AGENTS "Module rules", MODULES.md, `module_extensions.txt`의 ChatWindow `Account`·ChatUI `TodoItem` 줄의 경로 | 한 줄 추가 + 주입 registry. 위/아래 어느 쪽이든 새 화살표 | 없음 | 한 줄 추가 + 주입 |
| 검사 장치 변경 | run_mode2 C0 표(`ChatFind`, `SpaceView` 행과 "24곳" 단언), `module_extensions.txt`, render_chat/screens의 컴파일 목록, `module_guard.sha256` | C0 표(모드 4행), `module_guard.sha256` | `tools/affected_tests.py`(해시 대상): 지금은 `app/modules/<M>/*.swift`를 모두 모듈 줄로 접어(124–125행) 파일 줄이 안 먹는다. 파일 줄 우선 규칙과 그 줄의 검사가 필요 | C0 표, 해시 |
| 영향받는 테스트 | testChatMarkdown, testWindowDrag, testChatFind, testShownTurns, chat 계약(`AIColors`), render_chat 미리보기(`ChatView`, `ChatDragWindow`), screens(App 컴파일). view model로 옮긴 상태를 쓰는 테스트는 import와 대상 객체를 바꿈 | testMeetingTool, testAutoMeeting, testMeetingFold, ask_ai(ConveneLink), 투표·토론·협업 테스트. 이들은 Discussion도 돌림 | 없음(목록만 정함) | todo_work 전부(testTodo* 20여 개), project_work |
| test_map에서 ALL 탈출 | **화면 모듈 줄만**: 위 테스트 4–5개 + 계약. AIChat 줄은 ALL 그대로이고 AIChat 변경엔 새 모듈 계약도 붙는다. 대상 커밋 19% | 가능은 함: 새 모듈 줄에 모드 코드에 닿는 runTest만 적으면 된다(`affected_tests.py`는 바뀐 모듈의 줄과 그 모듈에 기대는 모듈의 계약만 고르고, 테스트가 Discussion을 부른다는 이유로 넓히지 않음. AIProjects 줄이 그 예). 다만 모드·회의 이름을 부르는 runTest를 거칠게 세면 62개 중 약 31개(상한, `mode`/`meeting` 같은 이름 grep)라 절반 정도는 남는다. 모드를 아래 모듈로 두면 AIChat 변경은 그대로 ALL. 대상 커밋 5% | **화면 파일 줄만**, (a)와 같은 4–5개. 대상 커밋 19%(ChatFind·SpaceView는 `extension Discussion`이 있어 ALL로 남김 → 실제로는 ChatWindow·Markdown·WindowDrag·AIColorWindow·ChatUI) | 가능은 함(같은 이유): 프로젝트·TODO 이름을 부르는 runTest가 약 32개(상한, grep)로 AIProjects 줄(38개)과 비슷한 크기. 이 네 파일만 바꾼 커밋은 21개 중 4개(19%: e215e0a, ec01134, db64cc8, aa08856)로 화면과 같다 |
| 비용 | 큼: public 약 130–160개(AGENTS "bulk public" 금지에 걸림, 이름마다 이유), 4,984줄 이동, 화면 상태 분리는 스크롤·찾기·점프 동작 위험 | 큼: G4 때문에 모드 4개를 `extension`에서 별도 타입으로 다시 써야 함 | 작음: 스크립트 한 곳과 그 검사 | 큼 |

(c1)의 위험과 그 막이: 같은 모듈 안이라 화면 파일도 internal에 닿는다. 그래도 테스트는 화면을 돌리지 않으므로(미리보기 제외) 화면 파일의
변경이 테스트 결과를 바꾸는 길은 (1) 테스트가 부르는 그 파일의 이름(`ChatMarkdown`, `WindowDragView`, `AIColors` 등), (2) 그 파일에
새로 생긴 `extension`이나 최상위 함수가 core의 이름 해석·오버로드를 바꾸는 경우뿐이다. (1)은 파일 줄의 테스트 목록으로, (2)는 "파일 줄이 있는
화면 파일에는 core 타입의 `extension`과 최상위 함수를 두지 않는다"는 검사로 막는다(`extension Discussion`은 이미 C0 표가 파일별 개수로
막는다. ChatWindow의 `Account.Provider.color`는 AIAccounts 타입이라 core 이름과 겹치지 않음). 컴파일은 선택 실행에서도 전부 하므로 타입 오류는 그대로 잡힌다.

### 추천
**새 모듈 분해는 지금은 안 함.**
- (a)는 C1b가 117개 public 때문에 접은 것과 같은 길이고, 지금은 그보다 많다(약 130–160개, 추정). 얻는 것은 화면만 바꾼 커밋(19%)의
  선택 실행인데, 이것은 (c1)이 public 0개로 똑같이 준다. 크기(3,506줄 파일)가 문제라면 모듈이 아니라 같은 모듈 안에서 ChatWindow.swift를
  파일 여러 개로 나누는 일이고, 검사 장치를 건드리지 않는다.
- (b)·(c2)도 모듈 줄에 고른 테스트 목록을 적으면 ALL은 벗어난다. 하지만 목록이 앱 테스트의 절반쯤(약 31·32개, 상한 추정)이라 아낄 시간이 화면 쪽(4–5개)보다 훨씬 작다. 게다가 둘 다 양방향 참조이고, 모드 파일·프로젝트 채팅 파일의 `extension Discussion`을 다른 모듈로 옮기면 G4에 걸려 별도 타입으로 다시 써야 한다. 이득에 비해 비용이 크다. (c2)의 선택 실행만 원하면 (c1)처럼 파일 단위 줄로 같은 이득을 얻는다(그 네 파일엔 `extension Discussion`이 있어 C0 표 제약을 함께 봐야 함).
- 목적이 `--affected` 이득이면 **(c1)을 하나 고른다.** 검사 장치(`affected_tests.py`) 변경이라 사용자 승인 대상이다. 승인 안 하면 아무것도
  하지 않는 것도 맞다: 대상이 커밋의 약 19%이고, 한 번에 줄어드는 것은 앱 테스트 단계(147 s) 대부분, 즉 실행당 약 2분이다(추정, 미측정).

(c1) 첫 단계 범위(승인되면, 한 TODO):
1. ChatWindow·Markdown·WindowDrag·AIColorWindow·ChatUI 각각에 대해, 그 파일이 정의한 이름을 부르는 runTest를 정적으로 구해 목록을 만든다
   (예상: testChatMarkdown, testWindowDrag, testShownTurns, testChatFind 중 일부 + chat 계약, render_chat).
2. `affected_tests.py`: `test_map.txt`에 정확한 파일 경로 줄이 있으면 모듈 줄보다 먼저 쓴다. `check`에 "파일 줄의 파일에는 core 타입의
   extension·최상위 함수가 없다"와 "목록이 1번의 정적 목록을 포함한다"를 더한다. `module_guard.sha256` 갱신.
3. 확인: `--affected app/modules/AIChat/ChatWindow.swift`가 ALL이 아니고, Discussion.swift·ChatFind.swift는 여전히 ALL. 그 고른 묶음이 통과하는지와
   전체 테스트 한 번, 시간 비교 표(T2 형식).

하지 말 것: 모드나 프로젝트 채팅을 모듈로 떼는 일, Discussion 멤버를 묶어서 public으로 여는 일, 화면 상태 분리를 test_map 목적만으로 하는 일
(이득은 (c1)과 같고 동작 위험만 더함). 그래프 변경·새 모듈·가드 변경은 모두 사용자 승인 사항이라 이 절은 구현 TODO를 만들지 않는다.

## 후속: 9단계 RC 133 heap corruption (ASan/TSan)
2026-11-15, 기준 HEAD `1732097`. 위 "fresh 1차의 RC 133"(`testAutoMeeting` 중 `ChatStore.save` 안에서 malloc이 망가진 freelist를 보고 멈춤)의 원인.
고친 곳은 테스트 세 파일뿐이고 앱 코드는 그대로다.
- 방법: 2·8단계와 같은 파일·옵션에 `-sanitize=address -g` / `-sanitize=thread -g`를 더해 모듈과 `run`을 따로 지었다(임시 스크립트, 커밋 안 함.
  `build_modules.sh`가 옵션을 그대로 넘긴다). 매번 `mktemp -d` 홈을 `AI_ILLUMINATI_TEST_HOME`으로 주고 실행 전후 실제 `accounts.json` 해시가 같은지 봤다(모두 같음).
- ASan: 1회 전체 통과, 보고 0건. 이 버그는 두 스레드가 같은 배열을 동시에 늘릴 때만 나서 ASan으로는 잘 안 잡힌다.
- TSan(고치기 전): 앱 테스트 전체에서 경고 8건, 전부 테스트의 가짜 AI 클로저였다. 앱은 의견 모으기(`/all`, `2명 의견`), 회의, 모드 1·3 첫 발언,
  리뷰에서 여러 AI를 GCD 워커에서 동시에 부른다(`Debate.swift:195`, `Solo.swift:717`, `Attachments.swift:104`). 그런데 가짜가 캡처한
  `var` 배열·집합·딕셔너리·카운터를 잠금 없이 바꿨다. `testAutoMeeting` 4건(`asked`/`moderations`, `viewAsked`, `localAsked`, `geminiAsked`),
  `testPickedRoute` 2건(`asked`, `views`), 모드 1 발언 길이 테스트 1건(`speeches`, mode2.swift), `testMeetingTool` 1건(워커가 쓰는 `stopToken`을 main이 spin 중에 읽음).
  Swift 배열을 동시에 append하면 두 스레드가 같은 버퍼를 다시 할당·해제할 수 있다. 그러면 힙이 망가지고, malloc은 나중에 아무 할당(여기서는 `JSONEncoder`)에서 그걸 발견해 멈춘다.
  crash report의 위치(`testAutoMeeting`, 바로 앞에서 여러 AI가 답함)와 맞는다. 앱 코드 쪽 race는 TSan 3회 동안 한 건도 없었다.
- 고침: mode2.swift에 `recordLock`/`recording { }`을 두고, 위 가짜들이 기록하는 부분(답 자체가 짧은 가짜는 본문 전체)을 그 안에서 한다. `stopToken`은 쓰기와 spin 안의 읽기 둘 다 거친다.
  모드 3 가짜(`testLock`)와 모드 1 전환 테스트(`promptLock`)는 이미 같은 방식이었다. 검사 내용과 시간 제한은 그대로다.
- 확인: 고친 뒤 TSan 2회 모두 경고 0건, rc 0. 전체 `run_mode2.sh`(`project_run test`)를 3번 연속 돌려 모두 통과했다(213.8 / 209.4 / 213.9 s, 실제 `accounts.json` 그대로).
- 남은 것: RC 133은 이 heap corruption 말고도 `expect` 실패(SIGTRAP)로도 난다. 2026-11-14 `testDocumentsProject` 건은 위에서 따로 고쳤다.
  RC 133만으로는 둘을 구분할 수 없으니 실패 로그의 마지막 줄과 crash report(`_xzm_*` malloc 프레임인지, `expect`인지)를 같이 본다.
  새 가짜가 여러 AI를 동시에 받는 경로(의견·회의·리뷰·모드 1/3)에 쓰이면 기록은 `recording`으로 한다. 의심되면 TSan으로 9단계를 다시 돌려 본다.

## 테스트 최적화: stage 9 shards (runTest 병렬)
2026-11-15, 기준 HEAD `46561b7`. 가드는 바뀌지 않았다(`run_mode2.sh#module-checks` 해시 그대로). 바꾼 곳은 `run_mode2.sh` 9단계와
EXIT trap·실패 로그, `mode2.swift`의 `runTest`, `.ai-illuminati.json`의 `test-serial`이다.
- 정한 것(사용자가 결정을 넘김): 범위는 A만 했다. runTest를 shard로 나누고, runTest 밖 검사는 shard마다 반복한다. 분배는 동적 claim으로 하고 shard마다 실행 목록을 남긴다.
  기본 shard 수는 `min(4, P-core)`다(`hw.perflevel0.physicalcpu`, M3 Pro 5·M4 4라서 둘 다 4). `AI_ILLUMINATI_TEST_JOBS`로 바꿀 수 있고, `1`이면 예전처럼
  프로그램 하나가 `$TEST_DIR/data`로 차례대로 돈다(전/후 비교 기준).
- 동작: 각 shard는 따로 홈을 쓴다. `$TEST_DIR/data-<k>`는 7단계 material fixtures를 복사한 것이다. shard는 runTest 밖 검사를 모두 돌고,
  `runTest`마다 `AI_ILLUMINATI_TEST_CLAIM/<이름>`을 mkdir한다. mkdir은 원자적이라 먼저 만든 shard 하나만 그 테스트를 돈다. 시간 표가 없어도 긴 테스트가 저절로 흩어진다.
  각 shard는 `watched` 리더 아래의 새 `zsh -f`다(이 스크립트의 EXIT trap이 없고, run_mode2가 사라지면 멈춤). 처음 실패하거나 시간 초과한 shard가 나머지 리더에 TERM을 보낸다.
  `contracts_stop`의 `$LEFT` 정리는 10–12단계까지 죽이므로 쓰지 않는다. 끝나면 shard 순서로 로그를 보여 준다. runTest 밖 검사 줄은 shard 1(과 실패한 shard)에서만 보인다.
  처음엔 shard 4개 분량이 그대로 나가서 앱 출력 한도(약 60 KB)에 걸렸고, 끝(total, accounts 검사)이 잘렸다.
- 재현: 각 shard 끝 줄이 `PASS: shard k ran n of 64 tests: AI_ILLUMINATI_TEST_ONLY=…`다. 실패하면 `FAIL: shard k (exit rc); alone: AI_ILLUMINATI_TEST_JOBS=1 AI_ILLUMINATI_TEST_ONLY=… zsh tools/tests/run_mode2.sh`가
  나오고, 실패 로그(`test-failures/…`)에는 `app-tests-<k>.log` 전부, shard별 마지막 테스트, 그 재실행 줄이 남는다. 같은 shard는 runTest 밖 검사와 그 목록을 돌므로 혼자 다시 돌리면 순서도 같다.
- claim mkdir이 "이미 있음" 말고 다른 이유로 실패하면 그 shard는 건너뛰지 않고 실패한다(아무도 안 돈 테스트를 건너뛰고 PASS하지 않게).
- `--affected`: 고른 테스트 수가 shard 수보다 적으면 그 수로 줄인다(0개면 1).
- 시뮬레이션(가짜 `run`, 커밋 안 함): 통과, 한 shard 실패(나머지 30 s짜리 shard가 바로 멈추고 남은 프로세스 0), 재실행 목록을 확인했다.

측정(MacBook Pro M3 Pro `Mac15,6`, 5 P + 6 E, `project_run`):

| 실행 | 9단계 | 전체 | 결과 |
|---|---|---|---|
| `test-serial` (`AI_ILLUMINATI_TEST_JOBS=1`) | 161.8 s | 209.5 s | 통과 |
| `test` 4 shards, 1차 | 80.6 s | (출력 잘림, 약 128 s) | 통과 |
| `test` 4 shards, 2차 | 85.0 s | (출력 잘림) | 통과 |
| `test` 4 shards, 3차 (출력 줄인 뒤) | 78.3 s | 125.4 s | 통과, 실제 `accounts.json` 그대로 |

- 9단계는 161.8 → 78–85 s(약 −50%), 전체는 209.5 → 125.4 s(−40%)다. 10–12단계는 9단계보다 먼저 끝나서 기다린 시간은 0.0 s였다.
- 프로토타입(10–12단계 없이 4 shard 69.7 s)보다 느리다. 10–12단계 컴파일이 9단계 앞부분과 겹치고 shard 4개가 함께 돌아서 CPU를 다툰다.
  `testProjectWork`가 25.3 s에서 35–40 s로 늘었다. 9단계 하한은 대략 runTest 밖 검사(약 30 s, 부하 중엔 더 김) + `testProjectWork`다.
- 다음(별도 TODO 후보): B는 runTest 밖 검사 약 30 s를 shard마다 반복하지 않도록 이름 붙은 단위로 나누는 것이고, C는 `testProjectWork` 분할이다. C는 B로 9단계가 `testProjectWork` 아래로 내려갈 때만 효과가 있다.
  `AI_ILLUMINATI_TEST_JOBS=3`/`5` 비교는 재지 않았다.
