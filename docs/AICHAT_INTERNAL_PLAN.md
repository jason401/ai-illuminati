# 채팅 내부 정리 계획: E1~E6 (2026-12-26, HEAD aa48fe9)

현재 진행 상황은 [유지보수 계획 1~6차](MAINTENANCE_ROADMAP.md)에서 확인한다. 아래는 최초 계획과 이후 작업 기록이다.

최초 작성 당시에는 계획 단계였다(41/40 다음 묶음). `docs/THREE_PART_PLAN.md` E절의 별도 계획 문서다.
승인: 사용자 결정(2026-12-25)으로 E 단계는 승인 카드를 받지 않는다. 가드 변경(E2)과 판단(E6)은 이 문서에 적은
기준대로 AI가 하고, commit 메시지에 "가드 변경"·"판정"을 적어 나중에 되돌리기 쉽게 한다.
근거: 이 HEAD에서 `wc -l`, `rg`/`grep`, 짧은 `awk`로 셌다(1절). 줄 번호는 이 HEAD 기준이라 **각 TODO는 시작할 때 함수
이름으로 다시 찾고 숫자를 다시 잰다**. 이전 측정: `docs/aichat-split-measure.md`(2026-12-22, f8dd1e1, 세 묶음 모두 NO-GO).
선행: B 단계(14~24/40)가 끝나서 채팅은 모델을 `ChatModelAccess`(14/40, `Discussion.models`)와 `ModelHub`로만 부른다(G8 AIChat 0).

---

## 0. 목표

채팅 묶음(AIChat)이 계속 커지는 이유는 둘이다. (1) 화면 하나(ChatView)와 상태 하나(Discussion)에 모든 기능이
붙는다. (2) 실행 방식(회의·토론·투표·위임·Solo·Goal)이 전부 `extension Discussion`이라 Discussion의 상태를 `self`로
직접 읽고 쓴다. 그래서 일부를 떼어 모듈로 만들 수 없다(aichat-split-measure "Collaboration runs: NO-GO").

### 0.1 끝났을 때 참이어야 하는 것 (기계로 확인)

| # | 문장 | 확인 |
|---|---|---|
| I1 | `ChatWindow.swift`가 창 조립만 한다: 사이드바·입력·대화·머리는 각자 View 파일(E1) | 파일 목록 |
| I2 | AIChat에서 `extension Discussion`이 있는 파일은 E2 목록에 있는 것뿐이고, 목록은 줄기만 한다(실행 파일 Meeting·Debate·Vote·Collaboration·Delegate·ChatGoal이 빠짐. 실행이 아닌 것은 7.1. 남는 줄은 줄마다 이유) | E2 검사(실패) |
| I3 | Discussion에 `active*` 저장 변수가 없다. 한 번의 답에 필요한 값은 `TurnContext`로 인자로 간다 | `rg "var active[A-Z]" app/modules/AIChat` = 0 |
| I4 | Discussion은 facade: 상태는 `ConversationStore`·`ChatNavigation`·`RunScheduler`가 갖는다. 줄 수 목표는 없다(사용자 결정 2026-12-29: 크기 상한을 두지 않는다) | 파일 목록 |
| I5 | App이 보는 AIChat public 이름은 그대로다(이름·인자 같음. `@Published` 표시만 바뀔 수 있고 그때 `docs/api/AIChat.txt` 갱신 + MODULES.md 이유 한 줄) | S1, `rg "discussion\." app/macos` 결과가 고치지 않고 빌드됨 |
| I6 | `startTurn`의 실행 방식은 `ChatRun` protocol 값이다(Meeting·Debate·Vote·Collaboration·Sequential·옛 mode 1·Solo). 위임과 Goal은 `SplitScheduler`·`GoalScheduler`. Meeting·Debate·Vote·Collaboration·Delegate·ChatGoal 파일에 `extension Discussion`이 없다 | E2 목록에서 그 줄들이 빠짐 |
| I7 | Knowledge 묶음 `AIKnowledge` GO/NO-GO가 6절 기준표대로 판정되어 `docs/aichat-split-measure.md`에 적혀 있다 | 문서 |
| I8 | 사용자가 보는 동작은 그대로다 | 매 TODO 전체 테스트, 기존 기대값 그대로, E1은 미리보기 비교 |

라운드 8 끝(8-8)에 I2·I4·I6을 다시 확인한 결과는 7.2 6번에 있다.

### 0.2 하지 않는 것
- 기능 추가, 화면 모양 변경, 저장 형식(`Conversation`, chats 폴더, drafts·unread 파일) 변경.
- AIChat을 여러 모듈로 쪼개기. E6이 GO여도 **모듈 만들기는 이 문서 범위 밖**의 별도 TODO다(8절).
- worker 구조(`Discussion(workerFor:)`, 한 답마다 Discussion 하나) 없애기. E3·E5가 그 길을 열지만, worker를 값으로 바꾸는 건
  E5 뒤 별도 계획이다(7.1절).
- `DebateCancellation`·`AnswerProgress` 같은 옛 이름 정리(THREE_PART_PLAN D5 뒤 "옛 이름 정리" 후보, 별도).
- AGENTS.md에 규칙 추가: "Module rules" 절이 1,998/2,000자라(G6) E2 규칙은 MODULES.md "Rules"와 가드에만 둔다.

---

## 1. 지금 상태 (aa48fe9에서 직접 셈)

### 1.1 크기
- AIChat 29,589줄 / 모듈 전체 85,273줄 = 34.7%(S3 천장 36.3%, cap 25%).
- `ChatWindow.swift` 4,931줄(천장 4,963). 그중 `struct ChatView` 84~2536행 2,453줄, ChatView 전용 하위 View(2537~3261행:
  `TurnView` 2799~3261 포함)까지 합치면 약 3,180줄(TODO의 "약 3,200줄"). 나머지는 창(`ChatWindow` 3262), 입력
  (`ChatInputTextView` 3308, `MultilineInput` 3375), 패널·그림(3526~3985), 줄 표시(4096~4691), 색·아이콘·모델 고르기(4692~).
- `Discussion.swift` 2,414줄(천장 2,439). `@Published` 62개. public 멤버 63개(`docs/api/AIChat.txt`의 `Discussion.` 줄).
- `extension Discussion`이 있는 파일 23개(파일 줄): AgentRooms 134, Attachments 231(3개), ChatFind 210, ChatGoal 870,
  ChatSearch 255, ChatTools 194, Collaboration 256, Debate 412, Delegate 721, DeviceSync 642, Enterprise 366(2개),
  Meeting 492(2개), Peer 889, ProjectChat 1,109, ProjectCreate 374, RoomDocuments 91, Route 804, SidebarProjects 411,
  Solo 1,460(2개), SpaceView 733, SubRoomViews 409, TodoChatsApp 138, Vote 194.

### 1.2 ChatView가 읽는 것
ChatView에는 `@State`가 없다. 화면 상태는 전부 `Discussion`(`@ObservedObject var discussion`)에 있고, 그 밖에 shared
ObservableObject 13개를 observe한다. 그래서 어느 하나가 바뀌어도 ChatView 전체 body가 다시 계산된다.

| ChatView 구간(행) | 쓰는 shared 객체(횟수) | `discussion.` |
|---|---|---:|
| body 106~253 | layout 11, photo 8, pin 8, connect 3, sync(183·197행 `MacPanel`에 넘김) | 50 |
| 사이드바 `sidebar(top:)`~`remoteRow` 254~1081 | folds 38, todos 19, sync 10, connect 9, projectInfo 4, approvals 3, pin 1 (knowledge·outside는 inboxRow) | 145 |
| 채팅 `chatPanel`·`chat(notesShown:todoShown:)`·`teamSettings`·`transcript` 1082~1534 | pin 4, model 1, sync(1152행 `RemoteChatView`에 넘김) | 113 |
| 입력 `composer`~`addSharedMenu` 1535~2186 | model 21, folderSources 4, folds 2 | 185 |
| 머리줄·칩 `soloHeader`~`sequentialControls` 2187~2536 | model 7, modelChoices 4, todos 1, projectInfo 1 | 85 |

ChatView 안에서 `discussion.`은 134가지 이름, 578번 쓰인다. 행 구간과 **부르는 곳**은 다르다(리뷰로 확인):
`sharedFolders`·`popUpAddShared`·`addSharedMenu`(2093~2186, folderSources·folds를 씀)는 사이드바가 부른다(319행). 칩
`routeChip`·`accountChip`·`modelChip`·`localModelChip`·`effortChip`·`teamChip`(2257~2450)은 `messageBox`가 부른다(1631~1633행).
`collaborationControls`·`voteControls`·`sequentialControls`는 `teamSettings`가 부르고(1346~1350행), `teamSettings`는 `teamChip`의 popover다.
그 밖에 `@AppStorage aiColorsRevision`(104행, AI 색이 바뀌면 다시 그림)이 있다.

### 1.3 한 번의 답 상태 (`active*`)
Discussion.swift 114~138행. worker(`Discussion(workerFor:room:)`, 642행)가 답 하나를 맡고, `startTurn`(1432~1771행)이
1603~1612행에서 host의 값을 worker로 하나씩 복사한다. 이 변수들을 쓰는 곳(단어 일치):

| 변수 | 쓰는 곳 | 합 |
|---|---|---:|
| `activeWorkspace` | Discussion 16, Collaboration 8, ProjectChat 4, Attachments 4, Route 3, Solo 2, Meeting 2, ChatGoal 1 | 40 |
| `activeSessionRoom` | Discussion 4, Attachments 4, Meeting 3, Vote·Solo·Debate·Collaboration 각 1 | 15 |
| `activeImages` | Discussion 7, Attachments 3, Solo 1, ProjectChat 1 | 12 |
| `activePeerSession` | Peer 7, Discussion 2, ProjectChat 1 | 10 |
| `activeDocumentText` | Discussion 4, Attachments 4, Meeting 1 | 9 |
| `activeAdversarial` | Discussion 4, Debate 3, Meeting 1 | 8 |
| `activeMaterials` / `activeWorkspaceBackupPath` | Discussion 6·1, Collaboration 1·4, ProjectChat 0·2 | 7 / 7 |
| `activeSpeechLength` | Discussion 4, Vote 1, Debate 1 | 6 |
| `activeMeeting` / `activeHeldBy` / `activeHeld` | Meeting·Debate·Discussion | 5 / 4 / 2 |
| 그림 번호 `imageContext`·`imageNumber`·`nextPicture`(+`pictureLock`) | Discussion 22, Attachments 2, Solo 1 | 25 |
| `digestViews`, `runCancellation`, `steer` | Discussion·Solo·Meeting·ProjectChat·Delegate·SubRoomViews | 4 / 11 / 8 |

(3b9d648에서 이미 없음: 아래 스레드 사전은 `RunConditions.thinkingHard(_:)`/`picking(...)`(AIRuntime/Answerer.swift)와 `ChatCall.effort`로 값이 되었다. 5절 E3b.)
숨은 답 상태가 하나 더 있다: `Discussion.thinkingHard`/`picking`(766~790행)이 **스레드 사전**(`Thread.current.threadDictionary`)에
표시하고 `ChatModels.answer`(ChatModelAccess.swift 51~52행)가 `thinkingHardHere`와 `picksHere`(model·effort)를 읽는다. 표시하는 곳은
Attachments.swift 112행 하나다. 이 값은 **턴이 아니라 호출마다** 다르다: `hard`는 호출하는 쪽이 정하고(토론·투표 true, Solo는 여러 명일 때,
그림·YouTube false), `picks`는 계정마다(`chatPicks(account, room:)`) 다르다.

답 밖에서 host가 그림 번호를 바꾸는 곳도 있다: `reloadPictures`(400행~, 441행이 `owner.nextPicture`를 `pictureLock` 안에서 올림),
`startTurn`의 `nextPicture = Pictures.nextNumber(history)`(1581행). `holdMeeting`(Meeting.swift 344~351행)은 **새** worker를 만들고
`activeHeldBy`·`runCancellation`만 넣는다: 부모 답의 그림·자료·발언 길이는 받지 않는다.

`ChatModelAccess`(14/40): 채팅의 모델 호출은 `models.answer`·`ask`·`draw` 단어 일치 16곳(Discussion 5, Attachments 4, Solo 3,
ProjectChat 2, Collaboration 1, Peer 1. Discussion의 5는 선언·worker 복사가 섞였을 수 있어 E3b에서 코드만 다시 센다)이다. worker는 host의
`models`를 복사해 받는다(649행). 테스트는 `Discussion.models`를 가짜로 바꾼다(tools/tests 46곳).

### 1.4 실행 방식
`startTurn`이 if 사슬로 고른다(1603~1771행): 회의 `runMeeting`(Meeting.swift 146) / 판정 뒤 Solo·의견·회의 / Solo
`runSolo`(Solo.swift 797) / mode 4 `runVote`(Vote.swift 87) / mode 3 `runCollaboration`(Collaboration.swift 77) / 토론
`runDebate`(Debate.swift 193) / mode 2 `runSequential`(Discussion.swift 2099, private) / 옛 mode 1 `run(question:summary:…)`(Discussion.swift
1955, private, 1765행에서 부름). 그 밖에 `holdMeeting`(AI가 연
회의, Meeting.swift 328, 자기 worker를 만듦 344행), 위임(Delegate.swift: `openSubRoom` 193·`queueSub`·`drainSubs`·
`checkJoin`), Goal(`continueGoal`, ChatGoal.swift 591)이 있다. KnowledgeReview·ProjectMemoryCleanup은 숨은 회의를 Discussion으로
연다(`openMeeting`, `prepareMeeting`, `meetingTeam`, `runDebate`, `removeMeetings`, `backgroundMeetingWorker`, `finish`, `meetingBrief`;
단어 `Discussion` 15·5번). 그 입구 `KnowledgeReviewLink.run(in:)`/`runIfIdle(in:)`, `ProjectMemoryCleanupLink.runIfIdle(in:)`은 Discussion을
받는 public 함수다. 위임(Delegate)과 Goal은 `startTurn`의 가지가 아니다: 위임은 부분 방을 열어 다시 `startTurn`을 부르는 조정자이고,
Goal은 답이 끝난 뒤(`goalAfterRun`) 다음 턴을 거는 루프다(Goal 안의 작업은 ProjectChat의 Solo 경로).

### 1.5 이름 충돌
`ChatStore`는 이미 있다: `public enum ChatStore`(ChatRecords.swift 451, 디스크 읽기·쓰기·`Links`). 그래서 E4의 "ChatStore"는
**`ConversationStore`**로 부른다(rg로 0건 확인). `ChatNavigation`·`RunScheduler`·`TurnContext`·`ChatRun`은 0건이다.

### 1.6 App이 Discussion에서 쓰는 것
`app/macos`의 `discussion.`: conversations 17, open 8, currentID 7, boardProject 7, label 5, stoppingRooms 4, model 4,
markTodoDone 4, listedConversations 4, importingMaterials 4, current 4 외 약 30가지. main.swift 111행과 146행은 publisher
`discussion.$runningRooms`·`$importingMaterials`를 쓰고, AIChat의 TodoChatsApp.swift(13~15행)도 `$runningRooms`(`answeringChanged`)와
`subWaiting.count`를 쓴다. 그래서 **`runningRooms`·`importingMaterials`는 Discussion의 `@Published`로 남긴다**.
AIChat 안의 Binding: `$discussion.searchSide`·`searchKind`(ChatSearch 207·213), `$discussion.findText`(ChatFind 185),
`$discussion.sidebarSearch`(ChatWindow 274), `$discussion.inputHeight`(1611), `$discussion.teamSettingsOpen`(1687).
`Conversation`·`ChatTurn`은 AIChat의 public 타입이다(AIChatRecords가 아님).

---

## 2. 모든 E TODO 공통

- 동작 변화 0. 기존 테스트 기대값을 바꾸지 않는다. 가짜 `ChatModelAccess`의 **모양**(인자)이 바뀌는 것은 되지만 돌려주는 값과
  확인하는 값은 그대로다. 기대값을 바꿔야 하면 그 TODO 안에서 원인을 고치고, 원래 동작이 틀렸던 것이면 commit 메시지에 적는다.
- 확인: `zsh tools/tests/run_mode2.sh` 전체(AIChat 변경은 test_map에서 ALL), `zsh tools/check_modules.sh`(slow 포함),
  빌드(`zsh tools/build_app.sh --stage`; 서명 때문에 sandbox에서 실패하면 run_mode2의 컴파일로 대신하고 적는다).
- 파일을 새로 만들면: AIChat 모듈 파일은 `build_modules.sh`가 폴더째 읽으니 목록 수정이 필요 없다.
- public 이름은 새로 만들지 않는다. 새 타입은 전부 internal. S1 snapshot이 바뀌면 그 이유를 MODULES.md에 한 줄.
- 옮기는 commit과 고치는 commit을 나눈다: 먼저 "그대로 옮김"(git diff `--color-moved`로 확인), 그다음 접근 수준·호출부.
- 끝나면 E2 목록에서 그 TODO가 없앤 `extension Discussion` 줄을 지운다(목록은 줄기만 한다).
- commit·push까지.

---

## 3. E1 ChatView를 하위 View로 (위험 낮음)

목표: I1. ChatView의 상태는 이미 Discussion에 있어서(1.2) 하위 View로 나눠도 상태 주인이 바뀌지 않는다. 이것이 위험이 낮은 이유다.

**방식**
- 이미 따로 있는 struct(`TurnView`, 패널, 줄 표시)는 **파일만 옮긴다**. `private struct` → internal(`private` 삭제)만 바꾼다.
- ChatView 본체의 구간(사이드바, 입력, 머리줄)은 **진짜 하위 View struct**로 만든다:
  `struct ChatSidebar<Model: ChatSettings>: View { @ObservedObject var discussion: Discussion; @ObservedObject var model: Model; … }`.
  그 구간만 쓰는 shared 객체(1.2 표)는 하위 View로 옮겨서 observe한다. 그러면 TodoStore·SidebarFold가 바뀔 때 사이드바만 다시 그린다.
  ChatView body에는 `ChatSidebar(discussion: discussion, model: model, top: …)`만 남는다.
- `sidebar(top:)`처럼 인자가 있는 함수는 그 인자를 init 인자로. ChatView의 다른 private 함수를 부르는 곳은 그 함수를 같이
  옮기거나, 여러 곳이 쓰면 `ChatViewParts.swift`의 `enum ChatViewParts`(static 함수)로 둔다.

**파일 (새 파일 = 대략 줄)**
| TODO | 옮기는 것(aa48fe9 행) | 새 파일 |
|---|---|---|
| E1a | `TurnView` 2799~3261, `VoteResultView` 2608, `ModeChangeMarker` 2674, 줄 표시 4096~4691(`RunningRing`, `BusyChoiceCard`, `ParallelAnswers`, `AnswerColumnView`, `DigestedAnswers`, `DigestChips`, `WorkPlanView`, `GoalTurnLine`, `RememberedLine`, `KnowledgeCandidateLine`, `SkillChangedLine`, `ProjectRememberedLine`, 그 Fold 객체들) | `ChatTurnView.swift` ~560, `ChatTurnLines.swift` ~600 |
| E1b | 입력 3308~3455(`ChatInputTextView`, `MultilineInput`), 패널·그림 3526~4035(`AnswersPanel`, `NotesPanel`, `PictureStrip`, `InlinePicture`, `PictureMadeLine`, `PictureList`, `PhotoViewer`, `PhotoOverlay`, `AttachmentThumbnail`, `ImageAttachmentDropDelegate`, `EntryRow`. 그 안의 `SidebarMenuAction` 3677은 E1c로), `RemoteChatView` 2707~2798 | `ChatInput.swift` ~150, `ChatPanels.swift` ~600 |
| E1c1 | 사이드바 전용 struct만: `SidebarRowsHeight`·`CappedSidebarRows`·`SidebarRow`·`ChatChildren`·`ChildRoomRow`·사이드바 PreferenceKey·`SidebarMenuAction` | `ChatSidebarRows.swift` ~200 (옮기기만) |
| E1c2 | 사이드바 254~1081 + `sharedFolders`·`popUpAddShared`·`addSharedMenu` 2093~2186 | `ChatSidebar.swift` ~920 (struct, folds·todos·sync·connect·projectInfo·approvals·knowledge·outside·folderSources·pin observe) |
| E1d | 입력 1535~2092(`composer`, `meetingBar`, `messageBox`, mention·slash·draw, `plusMenu`, `waitingList`, `queueButton`, `composerAction`) + 칩 2257~2450(`routeChip`~`effortChip`, `teamChip`) + 팀 설정 `teamSettings` 1236~1356·`collaborationControls`·`voteControls`·`sequentialControls`·`ParticipantDropDelegate` | `ChatComposer.swift` ~1,000 (struct, model·modelChoices·folds observe) |
| E1e | 머리줄 `soloHeader` 2187~2256(todos·projectInfo observe), `transcript`·스크롤 1357~1534 | `ChatHeader.swift` ~90 (struct), `ChatTranscript.swift` ~200 (ChatView extension: 스크롤 identity 유지) |

- 하위 View마다 AI 색을 그리면 `@AppStorage(AIColors.revisionKey, store: .app)`를 같이 둔다(지금 ChatView 104행. 빠지면 색 바꿈이 안 보임).
- 행 범위는 위치일 뿐이고 **부르는 곳**(1.2 끝)이 어느 View로 갈지를 정한다. 각 TODO는 옮기기 전에 옮길 함수마다 부르는 곳을 rg로 확인한다.

E1e 뒤 `ChatWindow.swift`에는 ChatView body·`chatPanel`·`chat(notesShown:todoShown:)`, `ChatWindow`, `ChatLayout`, `CopyButton`,
`AIColors`, 아이콘, `ChatModelChoices`가 남는다(추정 800~1,050줄).

**테스트**
- 미리보기 비교: 시작 전에 `zsh tools/tests/render_chat.sh /tmp/e1-before`와 옵션별(`--answers-panel`, `--todo-goal` 등 스크립트에
  있는 것 전부)을 찍고, 끝나서 `/tmp/e1-after`에 다시 찍어 파일마다 비교한다(`cmp`; 다르면 두 PNG를 직접 보고 차이를 설명).
  미리보기는 격리된 임시 홈에서 돈다(스크립트가 `mktemp -d`).
- `testSidebarPin`, `testSidebarProjects`, `testWorkingChats`, `testShownTurns`, `testChatFind`, `testChatSearch`,
  `testUnreadChats`, `testRoomDrafts`, `testSubRoomScreens`, `testWindowDrag`, `testChatNotes`, 그다음 전체.

**위험**
| 위험 | 대비 |
|---|---|
| 하위 View로 바꾸면 SwiftUI identity가 바뀌어 스크롤 위치·포커스·popover가 풀림 | 스크롤(`ScrollViewReader`, `transcriptGeneration`)과 입력 포커스(`focusRequest`)는 E1e까지 ChatView에 두고, struct로 바꾸는 건 사이드바·입력·머리줄만. 실기: 긴 대화 스크롤, ⌘F, @멘션 목록, / 목록, 팀 설정 popover |
| 하위 View가 shared 객체를 observe하지 않아 갱신이 빠짐 | 1.2 표의 객체를 그 View로 옮길 때 rg로 그 구간의 `<name>.` 사용을 다시 세고, 0이 아닌 객체는 전부 observe |
| ChatView가 generic(`Model: ChatSettings`)이라 하위 View도 generic | 같은 generic 인자를 그대로 받는다(`any ChatSettings`로 바꾸지 않음: 성능·동작 변화) |
| UI를 고치는 다른 TODO와 같은 파일 충돌 | E1은 한 TODO씩 바로 push. 시작할 때 `git log -3 -- app/modules/AIChat/ChatWindow.swift` 확인 |

---

## 4. E2 규칙: 새 기능을 `extension Discussion`으로 만들지 않기 (위험 낮음, 가드 변경)

목표: I2. 지금 23개 파일이 Discussion을 넓힌다. 새 기능이 24번째가 되지 않게 막고, E3~E5가 줄일 때마다 목록을 줄인다.

**바꿀 것**
- `tools/module_extensions.txt`(G4 목록, 가드 파일)에 새 종류의 줄: `own<TAB>app/modules/AIChat/<file><TAB>Discussion<TAB><이유>`.
  1.1의 23개 파일을 한 줄씩. 머리 주석에 "own 줄: 모듈 자기 타입. 목록 밖 파일의 extension은 실패. 줄은 지우기만 한다".
- `tools/check_modules.py`(G4 부분): AIChat의 `*.swift` 중 `extension Discussion`(G4가 이미 잡는 모양: `public`/`private`,
  `@MainActor` 같은 인자 없는 attribute, `extension AIChat.Discussion`)이 있는데 `own` 줄이 없는 파일은 **실패**. 나머지 G4는 경고 그대로.
  `own` 줄이 가리키는 파일에 extension이 더 없으면 경고(지울 줄을 알려 줌).
- 지금 `g4_extensions()`(check_modules.py 85~114행)는 전역 `ROOT`·`failures`·`warnings`를 쓴다. 복사본으로 시험할 수 있게
  `root`를 받는 함수(`own_extension_problems(root)`)로 뺀다. 기존 G4 출력은 그대로.
- 테스트: 지금 `tools/tests/test_module_dependencies.py`는 G1(`check_module_dependencies.py`)만 시험한다. G4 Discussion 규칙은
  새 `tools/tests/test_own_extensions.py`(가드 파일로 hash 목록에 추가)로: 임시 폴더 복사본에서 목록 밖 새 파일의
  `extension Discussion` → 실패, `public extension Discussion`·`@MainActor extension Discussion`·`extension AIChat.Discussion` → 실패,
  목록 안 파일 → 통과, 다른 모듈의 같은 이름 타입 → 무관, 목록에 있는데 extension이 없는 파일 → 경고.
- `docs/MODULES.md`: Guards 표 G4 줄에 한 문장, "Rules"에 "새 채팅 기능은 자기 타입(값·protocol·`ChatRun`)으로. Discussion을
  넓히지 않는다(E2 목록)". Exceptions의 G4 문장과 G4를 실패로 바꾸는 조건 (3) "17 lines"는 `own` 줄을 빼고 센다고 적는다(다른 모듈 타입 17줄은 그대로).
- `g4_extensions()`(96~101행)는 지금 모든 줄을 3열 `file<TAB>type<TAB>reason`으로 읽는다. `own` 줄(4열)은 따로 읽고(열 수·이유 확인) 기존 `allowed`에 섞지 않게 같이 고친다.
- run_mode2는 Python 테스트를 자동으로 찾지 않는다: `# >>> module checks` 블록에 테스트가 하나씩 적혀 있다(`test_module_dependencies.py`, `test_model_access.py`). 그 블록에 `test_own_extensions.py` 줄을 넣는다(블록 hash `run_mode2.sh#module-checks`도 바뀜).
- `zsh tools/check_modules.sh guard > tools/module_guard.sha256`로 hash 갱신(G7. `guard`는 출력만 한다). 새 테스트 파일도 hash 목록에 넣는다.

**테스트**: `python3 -B tools/tests/test_module_dependencies.py`, `zsh tools/check_modules.sh`, 전체 run_mode2(가드 블록 포함).

**위험**: 정규식이라 놓치는 모양(`@available(...) extension Discussion`)은 G4의 알려진 한계와 같다(MODULES.md에 이미 적힘).
E3~E5 중에 줄을 지우는 걸 잊으면 경고가 남는다 → 2절 공통 규칙.

---

## 5. E3 `TurnContext` (위험 높음)

목표: I3. 한 번의 답에 필요한 값(1.3)을 Discussion의 변수 대신 값 하나로 묶어 실행 함수에 인자로 넘긴다. E5의 `ChatRun`이 받는 값이 이것이다.

**모양 (TurnContext.swift, internal)**
```swift
struct TurnContext {                    // 값으로 넘긴다(inout 아님: 실행들이 escaping closure에서 잡기 때문)
    let room: UUID
    var sessionRoom: UUID?
    var documentText = "", materials: [RoomDocument] = []
    var workspace: WorkspaceBinding?
    var adversarial = false, meeting = false, heldBy: String?
    var speechLength = SpeechLength.unlimited
    var digestViews = false
    let cancellation: DebateCancellation?
    let steer: SteerChannel?
    let models: ChatModelAccess          // 14/40 seam: 이 답의 모델 호출은 전부 turn.models로
    let answer: (Account, String, TimeInterval) -> Result<String, ModelFailure>   // 옛 mode 1·2의 `request`가 부르는 `Discussion.answer`(테스트가 바꿈, 552·647행)
    let pictures: TurnPictures           // 공유되는 가변 상태라 class
    let shared: TurnShared               // 답 중간에 closure 안에서 바뀌는 값(peerSession, workspaceBackupPath 등)
}
final class TurnPictures {             // activeImages·imageContext·imageNumber·nextPicture + pictureLock
    func copy() -> TurnPictures         // worker로 넘길 때 새 상자(지금은 값 복사라 host와 공유되지 않음)
}
final class TurnShared { … }           // lock으로 지키는 상자. 어느 필드가 여기 오는지는 E3a의 목록이 정한다
```
- **값으로 넘긴다.** `runDebate`·`runVote`·`runCollaboration`·`runSolo`·ProjectChat의 Solo 경로·`beginPeer`는 상태를 escaping closure
  (`DispatchQueue.global().async`, `ChatCall.run`, `PeerLink.Session`)에서 잡는다. Swift는 escaping closure에서 `inout` 인자를 못 잡는다.
  그래서 실행 함수는 `_ turn: TurnContext`를 받고, closure에는 그때의 복사본을 넘긴다. 답 중간에 바뀌어 **뒤의 closure가 새 값을 봐야 하는** 필드
  (지금 `activePeerSession`·`activeWorkspaceBackupPath`가 후보)는 `TurnShared` 상자로 옮긴다. `workspace`처럼 한 경로 안에서 바꾸고 그 뒤 호출에
  인자로 주는 값은 지역 `var` 복사로 충분하다(1649·1714행은 worker에서 바꾼 뒤 바로 `beginPeer`·`runSolo`로 넘김).
- 그림 번호는 한 답 안에서 여러 호출이 동시에 늘린다(`pictureLock`, 137행). 그래서 class 상자다. **worker로 넘길 때는 `copy()`**: 지금 1612행이
  값을 복사하므로 host와 worker가 같은 상자를 쓰면 동작이 바뀐다. host가 답 밖에서 그림 번호를 바꾸는 곳(`reloadPictures` 441행, `startTurn` 1581행)은
  host의 상자를 바꾼다(지금과 같음).
- `holdMeeting`(Meeting.swift 344~351행)은 **새 `TurnContext`**를 만든다: `models`, 자식 취소 토큰(`cancellation.child()`), `heldBy`만.
  `turn.forWorker()`로 부모 값을 넘기면 지금 받지 않는 그림·자료·발언 길이를 받게 되어 동작이 바뀐다.
- 테스트가 바꾸는 `Discussion.models`는 그대로 둔다. 새 턴이 그 값을 `TurnContext.models`로 가져가서 테스트 46곳은 안 바뀐다.
- `thinkingHard`/`picking`(스레드 사전, 3b9d648에서 이미 값 인자: E3b 참고)은 **`TurnContext`에 넣지 않는다**: 호출마다 다르다(1.3). `ChatModelAccess.answer`가 호출 인자로 받는다:
  `answer(_:prompt:timeout:cancel:web:hard:picks:)`, 기본값 `hard: false, picks: (nil, nil)`(지금 표시가 없을 때와 같음). 가짜 구현은 인자만 늘어난다.

**단계**
- **E3a 값 도입, 호출부 그대로**: `TurnContext`·`TurnPictures`·`TurnShared` 추가, Discussion에 `var turn: TurnContext?`(실제로는 항상 있는 값: 아래 "E3a 결과"). 지금의 `active*`·그림 변수는
  `turn`으로 읽고 쓰는 계산 속성(forwarding)으로 바꾼다. 1603~1612행의 복사는 `worker.turn = turn.forWorker()` 한 줄. 동작 변화 0.
  여기서 두 목록을 이 문서 5절에 적는다: (1) 답 밖에서 `active*`·그림 변수를 읽고 쓰는 곳(host가 답 전에 채우는 `prepare`·`startTurn`,
  `startDirectPicture`, `reloadPictures`), (2) 답 중간에 closure 안에서 바꾸는 필드(→ `TurnShared`).
- **E3b: 할 일 없음(2026-12-28 확인, 3b9d648)**. 스레드 사전은 이미 코드에 없고 hard·picks는 `RunConditions.thinkingHard(_:)`/`picking(...)`와
  `ChatCall.effort`(ChatModelAccess.swift)로 값으로 간다. 실행 함수의 `models.` → `turn.models.`는 E3c1~E3d2에서 파일마다 한다. 아래는 옛 계획(기록):
- ~~E3b 스레드 사전 없애기 + `models` 경로~~: `ChatModelAccess.answer`에 `hard`·`picks` 인자, Attachments 112행이 인자로 넘김, ChatModels가 인자를 읽음
  (51~52행). 실행 함수의 `models.` 호출 → `turn.models.`.
  **주의**: 스레드 사전은 같은 스레드에서만 보인다. 지금 표시한 스레드와 다른 스레드에서 `models.answer`에 닿는 경로가 있으면 그 경로는 지금 "hard 아님,
  picks 없음"이다. 인자로 바꿀 때 그 경로에는 지금과 같은 값(`false`, `(nil, nil)`)을 넘긴다. 새 테스트 한 개: 토론·투표·Solo 여러 명·그림 경로의 `answer`가
  받은 `hard`·`picks`가 지금과 같음(가짜가 기록, 기대값은 E3b 시작 때 옛 코드로 먼저 기록).
- **E3c1 회의 실행이 인자로**: `runMeeting`·`holdMeeting`(새 TurnContext)이 `turn`을 받고 `self.active*`를 안 읽는다(Meeting).
  **끝(2026-12-28)**: `runMeeting(_ turn:…)`, 회의 값은 `static meetingTurn(_:room:binding:appCalled:)`이 값으로 만든다. `runDebate`가 아직 worker의
  `turn`을 읽어서 `runMeeting`이 `self.turn = meeting` 한 줄로 넘긴다(E3c2에서 인자로 바꾸면 지운다). `prepareMeeting`은 배경 회의(KnowledgeReview·
  ProjectMemoryCleanup)용으로 남아 자기 `turn`에 `meetingTurn`을 적용한다. `holdMeeting`은 `TurnContext(room:cancellation: child, models: worker.models)`+`heldBy`.
- **E3c2 토론 실행이 인자로**: `runDebate`·`runVote`·`runCollaboration`·`runSequential`·옛 mode 1 `run(question:summary:…)`(Debate·Vote·Collaboration·Discussion).
- **E3d1 자료·판정 쪽**: Attachments(자료·그림 묻기), Route(`opinionView` 경로), ChatGoal의 1곳.
  **끝(2026-12-29)**: `requestDebate(_ turn:…)`(turn.workspace·sessionRoom·documentText·pictures, `turn.models.ask`), `collectPictures(_ turn:…)`
  (turn.workspace의 폴더, `turn.pictures.next`, 그림 그리는 AI·이 Mac도 `turn.models`), `sharePictures(_ turn:…)`(`turn.pictures`), `answerBusy(_ turn:…)`,
  `acquireWaiting(_ turn:…)`. Debate·Vote는 자기 `turn`, Solo·ProjectChat은 E3d2까지 `self.turn`을 넘긴다(부르는 시점에 읽던 것과 같은 값).
  `runMeeting`의 `self.turn = meeting` 다리는 지웠고, `answerBusy`는 읽기 전용 view를 넣은 값을 `self.turn`에 다리로 둔다(`runSolo`가 E3d2까지 읽음).
  `ChatCall.run`의 조건 closure는 sessionRoom을 CLI가 시작할 때 읽던 것을 값으로 읽는다: 답 중간에 안 바뀌는 필드라 같음(목록 (2)).
  worker의 기본 `turn`은 `TurnContext(models: host.models)`(`init(workerFor:)`): 배경 회의(KnowledgeReview·ProjectMemoryCleanup)가 `prepareMeeting`으로
  이 값을 쓰므로, 그 `requestDebate`가 지금처럼 host의 models(테스트의 가짜)로 부른다. 답 밖에서 chat에 직접 부르는 테스트는 `answerTurn(chat)`
  (run_conditions.swift: chat의 값 + chat.models)을 넘긴다. `reloadPictures`·`startDirectPicture`는 그대로(목록 (1): host 상자 / 번호는 지역 값).
- **E3d2 Solo 쪽**: `runSolo`와 그 아래(Solo, Peer의 `beginPeer`, ProjectChat의 Solo 경로). `activeWorkspace` 40곳 중 남은 것 전부.
  **끝(2026-12-29)**: `runSolo`·`soloInstruction`·`deliverSpaceBuild`·`drawSpacePictures`(Solo), `peerAnswer`·`beginPeer`·`notePeerOutcome`·`endPeer`·
  `peerInstruction`·`reviewChanges`·`requestedReview`·`markReview`(Peer), `runProjectSolo`(ProjectChat), `digestOpinions`(Route)가 `_ turn: TurnContext`를
  받는다. `models.` → `turn.models.`, `activePeerSession`·`activeWorkspaceBackupPath` → `turn.shared.*`, `activeImages`·`pictureLock`·`imageNumber` →
  `turn.pictures.*`, `digestViews`·`activeSessionRoom`·`steer` → `turn.*`. `startTurn`의 Solo·의견 분기와 `lock()`은 `worker.turn`의 지역 `var` 복사로
  넘기고, `answerBusy`의 `self.turn = turn` 다리를 지웠다. `TodoChatsApp.standIn`은 답 밖 호출이라 `TurnContext(room:cancellation:models:)`를 넘긴다.
  Solo·Peer·ProjectChat·Route에 `active*` 0(Discussion.swift에는 forwarding 선언·host `startTurn` 준비·`finish`만 남음).
  escaping closure(`DispatchQueue.global().async`, `PeerLink.Session`, `offerReview`, `ChatCall.run`)는 `turn` 복사본을 잡고, 답 중간에 바뀌는
  `peerSession`·`workspaceBackupPath`는 `turn.shared`로 읽는다(`ChatTurn.backupPath`는 `WorkspaceBackup.begin` 직후 턴에 저장, Undo는 저장된 턴에서 읽고
  CLI 실행 시 `WorkspaceInvocation`은 `turn.shared.workspaceBackupPath`를 읽음). 답 밖 테스트는 `answerTurn(chat)`.
- **E3e forwarding 지우기**: `active*`·그림 변수 계산 속성을 지운다. 컴파일 오류가 나는 곳이 남은 호출부다. I3 확인. 남는 곳으로 이미 아는 것:
  `finish(_:_:error:)`(2165행~)가 `endPeer(activePeerSession)`와 `runCancellation?.isCancelled`를 읽음 → `finish`가 `turn`을 받는다(E5의 `RunHost.finish`도).
  host의 `runFinished`·`cancelAll`·`runToken`(662·899~903행)과 `startDirectPicture`(328행, TurnContext 없이 worker를 만듦)는 `worker.runCancellation`을 읽는다 →
  `runCancellation`은 E3e에서는 worker의 저장 변수로 남기고(host가 멈춤 토큰을 읽는 길), `TurnContext.cancellation`과 같은 토큰을 가리키게 한다. 정리는 E4d(RunScheduler).
  **E3 끝(2026-12-29, E3a `2fb4739`→E3c1 `8bce0ce`→E3c2 `e8f0d8f`→E3d1 `82338db`→E3d2 `13d5c1d`→E3e 이 커밋)**: Discussion의 `active*`·`digestViews`·그림 forwarding 계산 속성 전부 삭제, `finish(_ turn:…)`·`endSolo(_ turn:…)`·`endVote(_ turn:…)`가 `turn`을 받음(`turn.shared.peerSession`·`turn.cancellation?.isCancelled`). `reloadPictures`·`startTurn` 그림 준비는 host의 `turn.pictures` 상자 사용, `startDirectPicture`·`backgroundMeetingWorker`도 `worker.turn`의 `cancellation`을 `worker.runCancellation`과 같은 토큰으로 연결. `runCancellation`은 host(`runFinished`·`cancelAll`·`runToken`·`debateCancellation`)가 멈춤 토큰을 읽는 길로 worker 저장 변수에 남기고 E4d(`RunScheduler`)에서 정리. I3: `rg "var active[A-Z]" app/modules/AIChat` = 0(`ChatApp.swift:24` `activeSharedFolders`는 `ChatSettings` 프로토콜 요구사항이라 제외). `Discussion.swift` 천장 2,275 → 2,264.

**E3a 결과 (2026-12-28, bdab56c 다음 commit, 줄 번호는 E3a 뒤 기준)**
`Parts/TurnContext.swift`에 세 값이 있고, Discussion은 `var turn = TurnContext()`(**항상 있는 값**, Optional 아님: forwarding하는 옛
저장 변수에 늘 값이 있었고 host도 답 밖에서 쓴다. `room`이 nil이면 답 밖의 값)를 가진다. `active*`·`digestViews`·그림 변수
(`activeImages`·`imageContext`·`imageNumber`·`nextPicture`·`pictureLock`)는 `turn`을 읽고 쓰는 계산 속성이다(Discussion.swift 119~145).
worker 복사는 `startTurn`의 `worker.turn = self.turn.forWorker(room:cancellation:steer:models:answer:)` 한 줄(1598행)이다:
옛 복사와 같은 6개(sessionRoom·materials·workspace·adversarial·speechLength·documentText) + `pictures.copy()`, `TurnShared`는 새 상자,
meeting·heldBy·digestViews는 기본값. 이를 위해 steer 채널 만드는 블록을 복사 위로 올렸다(main thread, 순서만 바뀜).
`turn.models`·`turn.answer`·`turn.cancellation`·`turn.steer`는 아직 아무도 안 읽는다(E3c부터). host의 기본 `turn.models`는 `ChatModels()`다.
테스트: `testImageEngine`에서 worker가 그림 번호를 늘려도 host의 `nextPicture`·`imageNumber`가 그대로이고 lock이 다른 상자임.

목록 (1) **답 밖에서** `active*`·그림 변수를 읽고 쓰는 곳 (E3e 때 `turn`을 받거나 host 값으로 남는 곳)
| 곳 | 읽기·쓰기 | 누구의 `turn` |
|---|---|---|
| `startTurn` 준비(Discussion.swift 1536~1550) | sessionRoom·materials·workspace(1540·1545 project는 읽기 전용으로)·adversarial·speechLength·documentText 씀 | host. 답마다 덮어쓰고 1598행에서 worker로 복사 |
| `startTurn` 그림(1561~1568, `pictureLock` 안) | activeImages·imageNumber·imageContext·`nextPicture = Pictures.nextNumber(history)` 씀 | host 상자. worker는 `copy()` |
| `startTurn` worker 복사(1598) | 위 값 전부 읽음 | host → worker |
| `startTurn`의 `worker.work.async` 안, 실행 함수 부르기 전(1615 `ProjectWork.acquire(worker.activeWorkspace)`, 1626~1629·1691~1695 의견 경로: digestViews·workspace = `Route.opinionView` 씀, 1721) | workspace 읽기·쓰기, digestViews 씀 | worker. 실행 함수에 인자로 넘기면 되는 값(지역 var) |
| `startDirectPicture`(292~) | **안 씀**: 번호는 지역 `number = Pictures.nextNumber(...)`이고 worker에는 `runCancellation`만 넣는다 | — |
| `reloadPictures`(407~, 448행) | `owner = host ?? self`의 `pictureLock`·`nextPicture`를 main에서 올림 | host 상자(답 중인 worker의 번호는 안 바뀜, 지금과 같음) |
| `prepareMeeting`(Meeting.swift 180~188) | sessionRoom·workspace·meeting·adversarial·documentText 씀 | 부르는 쪽: `runMeeting`(155, 답의 worker), `holdMeeting`(349, 새 worker), KnowledgeReview 1070·ProjectMemoryCleanup 63(`backgroundMeetingWorker` 684의 새 worker) |
| `holdMeeting`(Meeting.swift 340~351) | 새 worker에 `activeHeldBy` 씀 | 새 worker의 기본 `turn`(부모 값 안 받음, 5절대로) |
| `finish`(Discussion.swift 2141~, 2144 `endPeer(activePeerSession)`) | peerSession 읽고 nil로 | 답 끝(worker) |
| 테스트: runtime_app.swift 141(activeSessionRoom), run_conditions.swift 546(activeImages), meeting_tool.swift 79~92(workspace·sessionRoom·meeting·heldBy) | 씀·읽음 | E3e에서 `turn.` 필드로 바꿀 곳 |

목록 (2) **답 중간에** 한 closure가 바꾸고 뒤의 closure·코드가 새 값을 봐야 하는 필드 → `TurnShared`(lock)로 옮겼다
- `activePeerSession` → `turn.shared.peerSession`: `beginPeer`(Peer.swift 580)가 답 시작 때 넣고, ask_ai·request_review 도구 처리
  (`requestedReview` 698, `reviewChanges` 641, `markReview` 772, `peerInstruction` 620, `notePeerOutcome` 587, ProjectChat 671)가 **다른 스레드에서
  호출 시점에** 읽고, `endPeer`(607)가 nil로 만든다. Route 564·Discussion 의견 경로의 `endPeer(peer)` 뒤 `finish`(2144)는 nil을 봐야 두 번 닫지 않는다.
- `activeWorkspaceBackupPath` → `turn.shared.workspaceBackupPath`: Collaboration 85·89(시작)·103(`finishRun`, 비동기 끝에서 nil), ProjectChat 552에서 쓰고,
  `ChatCall.run` closure(Collaboration 67, ProjectChat 748)가 **CLI가 시작할 때** 읽는다. 쓰기가 closure 생성 전이라 대부분 복사로도 맞지만,
  멈춤 뒤 늦게 시작한 CLI가 nil을 보는 지금 동작을 지키려고 상자에 둔다.
- 그림(`activeImages`·`imageContext`·`imageNumber`·`nextPicture`)은 이미 `TurnPictures` 상자(`sharePictures` 463, `collectPictures` 258~261).
- 상자가 **필요 없는** 것: `activeWorkspace`(쓰기 ProjectChat 710·857·902·965, Solo 883, Route 560, Meeting 185, Discussion 1628·1693 모두 한 실행
  흐름 안에서 바꾸고 그 뒤 같은 흐름이 읽음 → 지역 `var`나 인자), sessionRoom·documentText·materials·adversarial·meeting·heldBy·speechLength·digestViews
  (실행 함수 시작 전에만 씀).

**테스트**: 전체 run_mode2. 특히 mode2.swift 위쪽 토론·투표·순서 사례(mode 2·3·4, 248~1670행), `testStartTurn`, `testAutoMeeting`,
`testMeetingTool`, `testMeetingFold`, `testCollabLog`, `testOpinionDigest`, `testPeerReview`, `testSoloContextGrows`,
`testChatThroughCLI`, `testQueuedMessages`, `testDocumentsProject`(자료), `testImageEngine`·그림 번호(`collectPictures`), `testChatGoal`,
`testTodoGoal`, `testTodoRunModes`, `testProjectWork`(백업 경로), `testFullAuto`. E3b의 새 hard·picks 테스트.

**위험**
| 위험 | 대비 |
|---|---|
| host와 worker가 같은 가변 상태를 공유하게 됨(지금은 값 복사) | `TurnPictures.copy()`, E3a에서 worker 값이 host와 독립인지 테스트 한 줄(worker에서 그림 번호를 늘려도 host 값 그대로) |
| 값 복사 때문에 closure가 옛 값을 봄(지금은 `self.activeX`를 그때그때 읽음) | E3a의 목록 (2)의 필드는 `TurnShared`로. 각 closure가 지금 읽는 시점을 E3c·E3d에서 확인 |
| 동시 호출(회의 발언자들)이 같은 필드를 바꿔 순서가 바뀜 | `TurnShared`는 lock, 그림은 `pictureLock` 그대로 |
| hard·picks 경로가 바뀌어 다른 모델 수준으로 답함 | E3b의 스레드 확인과 기록 테스트(옛 코드의 값을 먼저 기록) |
| 파일이 많아 한 TODO가 길어짐 | E3c·E3d는 둘씩 나눴다. 그래도 길면 시작 때 `task_split` |
| `holdMeeting`이 부모 값을 받게 됨 | 새 TurnContext(위). 회의 안 회의 테스트(`testMeetingTool`) |

---

## 6. E4 Discussion을 `ConversationStore` / `ChatNavigation` / `RunScheduler`로 (위험 중간)

목표: I4·I5. Discussion은 facade로 남는다: App과 AIChat의 다른 파일이 부르는 이름은 그대로이고, 속은 세 객체에 맡긴다.

**나누는 기준 (Discussion.swift의 지금 멤버)**
| 새 타입(파일) | 가져가는 것 | 남기는 것(Discussion) |
|---|---|---|
| `ChatNavigation` (ChatNavigation.swift, `final class: ObservableObject`) | 화면 상태 internal `@Published`: `answersPanel`(41), `viewingSpace`·`boardTab`(57·59), `inputHeight`, `sidebarSearching`·`sidebarSearch`·`searchSide`·`searchKind`, `awayFromBottom`, `shownTurns`·`reachedBottom`·`loadingEarlier`·`earlierRowInView`·`transcriptGeneration`, find 7개, `jumpTurn`·`jumpCount`, `notesPanelOpened`·`notesPanelClosedRooms`, `inboxShown`, `todoPanelOpened`, `teamSettingsOpen`, mention 4개(`draftMentions` 포함), `focusRequest`, slash·draw 6개, `imageDropActive`, `openEntries`, `childrenOpen`·`childrenClosed`, `meetingsAll`, `draggingProvider`·`draggingConversationID`, `splitPlanShown` (480~540행 중심) | public: `viewingRemote`, `viewingAssistant`, `viewingBoard`, `boardProject`, `hoverKey`, `hover(_:_:)`. 입력 내용 `draft`·`pendingImages`·`attachmentError`·`sessionNote`·`pickedRoute`(초안 저장·worker 전달과 묶임: E4b에서 store로 갈지 판단), `useClaude`·`useCodex`·`useGemini`(worker로 복사됨, 649행) |
| `ConversationStore` (ConversationStore.swift) | 저장·바꾸기: `change(_:save:_:)`, `changeTurn`, `changeWriting`, 초안 `RoomDraft`·`roomDrafts`·`stashDraft`~`loadDrafts`(2213~2318), 안 읽음 `unreadRooms`·`noteFinished`·`markSeen`·`writeUnread`·`loadUnread`(2319~2414), 이름·고정 `rename`·`togglePin`·`setPinned`, 마지막에 `conversations` 저장소 | public `conversations`·`currentID`·`current`·`conversation(_:)`·`listedConversations`·`open(_:)`·`deleteAll` 등은 Discussion이 store로 넘긴다. **부분 저장 조절**(`partialSavedAt`·`partialSaveQueued`·`partialSaveLock`, 1868~1885행)은 worker마다 따로라(채팅마다 2초) host 하나의 store로 옮기지 않는다: worker에 남기거나 방별(`[UUID: …]`)로 |
| `RunScheduler` (RunScheduler.swift) | `workers`, `subWaiting`, `joinWaiting`, `steers`·`steering`, `sendAfterStop`, `maxRunning`, `backgroundMeetingWorker`, `runFinished`, `afterRun`, `enqueue`, `flushQueue`, `stop(room:)`, `sendQueueNow`, `editQueued`·`removeQueued`, `runToken`, worker 만들기 4곳(Discussion 328·655·1603행, Meeting.swift 344행) | `runningRooms`·`stoppingRooms`·`importingMaterials`(public `@Published`, main.swift 111·146행과 TodoChatsApp 13~15행의 publisher), `hasWorkSlot`, `anyRunning`, `cancelAll()`. `splitRecords`·`splitPlans`(위임 카드)는 E5d로 |

- 세 객체는 Discussion이 만들어 갖는다(`let navigation`, `let store`, `let scheduler`). store·scheduler가 Discussion을 다시 불러야 하는 곳
  (Goal 뒤처리 `goalAfterRun`, `splitTurnEnded`, `removeMeetings`)은 `unowned let chat: Discussion` 대신 **작은 protocol**
  (`RunSchedulerHost`: 그 3~5개 함수)로 받는다. 순환 참조를 피하고, E5의 `RunHost`와 겹치면 합친다.
- **갱신 전달**: 지금 ChatView는 `discussion`만 observe한다. `ChatNavigation`·`ConversationStore`가 따로 ObservableObject가 되면 갱신이
  빠지므로, Discussion이 둘의 `objectWillChange`를 받아 자기 `objectWillChange.send()`를 부른다(지금과 같은 다시 그리기, main 스레드). E1의 하위
  View가 `navigation`을 직접 observe하게 되면 이 전달은 나중에 줄일 수 있다(별도, 성능 측정 뒤).
- **didSet 지키기**: `conversations.didSet`(16~24행: 지운 채팅의 노트 패널 정리, `ChatNotes.shared.discard()`)과 `currentID.didSet`(26~33행:
  `notesPanelOpened`·`answersPanel`·찾기·`showLatestTurns`·`pickedRoute`·`splitSeen`)은 옮긴 곳에서 같은 순서로 부른다. `currentID.didSet`은
  navigation 상태를 바꾸므로 E4a 뒤에는 navigation 함수를 부른다.
- **호출부**: `discussion.findOpen` 같은 internal 이름은 `discussion.navigation.findOpen`으로 기계적으로 바꾼다(sed 후 빌드).
  Binding(1.6의 6곳: ChatFind, ChatSearch, ChatSidebar의 `sidebarSearch`, ChatComposer의 `inputHeight`·`teamSettingsOpen`)은
  `$discussion.navigation.x`가 안 되므로 그 View가 `@ObservedObject var navigation: ChatNavigation`을 받거나 명시적 `Binding`을 받는다.
- public 이름은 Discussion에 남는다. `conversations`가 store로 가면 Discussion의 것은 forwarding 계산 속성이 되어 S1 snapshot의 `@Published`
  표시가 바뀐다 → `zsh tools/check_modules.sh snapshot` + MODULES.md 이유 한 줄. 이름·타입은 같다. 다른 App 파일이 `$conversations`·`$currentID`
  publisher를 쓰는지 E4c 시작 때 rg로 확인한다(aa48fe9에서는 `$runningRooms`·`$importingMaterials`만).

**단계**: E4a1 `ChatNavigation` 타입 + 찾기·검색·스크롤 상태(ChatFind·ChatSearch·ChatTranscript 호출부) → E4a2 나머지 화면 상태(패널·mention·slash·
draw·드래그, ChatSidebar·ChatComposer 호출부) → E4b `ConversationStore` 초안·안 읽음(독립된 저장 파일 두 개라 먼저) → E4c1 바꾸기(`change`·
`changeTurn`·`changeWriting`, 부분 저장은 worker에) → E4c2 `conversations` 저장소·facade·didSet·S1 → E4d `RunScheduler`.

**테스트**: `testRoomDrafts`, `testUnreadChats`, `testShownTurns`, `testChatFind`, `testChatSearch`, `testSidebarPin`,
`testQueuedMessages`, `testStartTurn`, `testWorkingChats`, `testTodoConcurrency`, `testTodoStartRace`, `testFinishedTodoCleanup`,
`testMoveChatToProject`, `testReuseBlankProjectChat`, `testChatNotes`(노트 패널 정리), `testDeviceSync`(store를 읽음), 미리보기(E1과 같은 비교), 전체.

**위험**
| 위험 | 대비 |
|---|---|
| 갱신 전달이 빠져 화면이 안 바뀜 | navigation·store 둘 다 전달 + 미리보기 비교 + 실기(찾기, 사이드바 검색, 답 패널, 채팅 바꾸기) |
| didSet이 빠져 노트 패널·찾기가 안 닫힘 | 위 "didSet 지키기", `testChatNotes`·`testChatFind` |
| 부분 저장 조절이 채팅 사이에서 섞임(동시에 답하는 두 채팅이 서로의 2초 저장을 막음) | 조절은 worker 또는 방별 |
| 실행 중 상태가 host/worker 사이에서 다른 객체로 감 | worker도 자기 scheduler를 만들지 않는다: worker의 scheduler 관련 호출은 지금처럼 host로(`host` 확인 그대로) |
| main 스레드 순서(afterRun이 같은 블록에서 다음 턴 시작, 686~689행 주석) | `runFinished`·`afterRun`·`flushQueue`를 한 객체로 같이 옮기고 호출 순서를 바꾸지 않는다. `testTodoStartRace`, `testQueuedMessages` |

**E4d 끝(2026-12-29, 이동 `08c69685` + 수정 커밋)**: `RunScheduler`(RunScheduler.swift, internal)가 `workers`·`steers`·`sendAfterStop`과
`runFinished`·`afterRun`·`enqueue`·`steerRead`·`flushQueue`·`registerWorker`·`runToken`을 갖고, worker 만들기 4곳(startTurn, 그림 바로 그리기,
holdMeeting, MeetingRunner.open)은 모두 `scheduler.makeWorker`를 거친다. Discussion은 `lazy var scheduler`(host만, `assert(host == nil)`)와
`RunSchedulerHost`(RunHost를 넓힌 protocol: runningRooms·stoppingRooms·hasWorkSlot·steering·prepare·sendToTodo·startTurn·selectImageLeader와 끝난 뒤
처리 5개)로 연결한다. 남긴 것: `runningRooms`·`stoppingRooms`·`steering`(`@Published`, 화면이 봄), `subWaiting`·`joinWaiting`(Delegate가 씀, E5d; 8-3에서 SplitScheduler로),
`maxRunning`·`hasWorkSlot`, `stop(room:)`·`sendQueueNow`·`editQueued`·`removeQueued`·`cancelAll`(forwarding). S1 변화 없음. Discussion.swift 2,207줄(기록만).

---

## 7. E5 실행 방식을 `ChatRun` protocol로 (위험 높음)

목표: I6. 실행 방식 하나가 값 하나다. Discussion을 넓히지 않고, 받은 `TurnContext`와 좁은 `RunHost`만 쓴다.

**모양 (ChatRun.swift, internal)**
```swift
protocol ChatRun {
    func run(_ turn: TurnContext, question: String, history: [ChatTurn], rules: String, host: RunHost)   // 값으로(5절)
}
// 실행이 채팅에 할 수 있는 일. worker Discussion이 구현한다(E5a). 처음 목록은 E5a 측정으로 정한다.
protocol RunHost: AnyObject {
    var model: any ChatSettings { get }
    func change(_ id: UUID, save: Bool, _ edit: (inout Conversation) -> Void)
    func changeTurn(_ id: UUID, _ index: Int, _ edit: (inout ChatTurn) -> Void)
    func changeWriting(_ id: UUID, _ index: Int, _ edit: (inout ChatTurn) -> Void)
    func finish(_ id: UUID, …)
    func label(_ account: Account) -> String
    func collectPictures(…) -> Pictures.Harvest
    …
}
```
- **RunHost 범위**: 실행 여럿이 쓰는 것만 둔다. 한 실행 종류만 쓰는 것은 그 역할의 host protocol(`SoloHost: RunHost`, 8-5)로, 계산만 하는 것은 static으로.
  숫자 상한은 두지 않는다(사용자 결정 2026-12-29, `test_run_host.py` 삭제).
- `startTurn`의 if 사슬(1.4)은 `let run: ChatRun = …` 고르기 + `run.run(turn, …, host: worker)`이 된다. 고르는 규칙은 그대로.
  (8-2: 고르기는 순수 함수 `Discussion.runChoice(…) -> RunChoice`, 그 뒤 `switch`.)
- `ChatRun`인 것(`startTurn`의 가지): `MeetingRun`, `DebateRun`, `VoteRun`, `CollaborationRun`, `SequentialRun`, `LegacyRun`(옛 mode 1 `run`; 둘은 8-2에서 삭제),
  `SoloRun`. `HeldMeetingRun`은 답 중간에 AI가 여는 회의라 `ChatRun`을 따르되 `holdMeeting`이 부른다.
- **`ChatRun`이 아닌 것**: 위임과 Goal(1.4). 위임은 `SplitScheduler`, Goal은 `GoalScheduler`로, 둘 다 `RunScheduler`(E4d) 위의 조정자다.
  `ChatGoal.settle`은 이미 `struct ChatGoal`에 있다.
- 실행이 쓰던 Discussion의 helper는 (1) 그 실행만 쓰면 그 값의 메서드로, (2) 여럿이 쓰면 `RunHost` 줄로, (3) 계산만 하면 static 함수로.
  이름이 이미 있으면 그 TODO에서 rg로 확인하고 피한다.
- 회의를 여는 쪽(KnowledgeReview, ProjectMemoryCleanup)은 높은 수준의 seam **`MeetingRunner.runBackgroundMeeting(…)`** 하나로 부른다(회의 방 열기,
  `prepareMeeting`, `meetingTeam`, `backgroundMeetingWorker`, `runDebate`, `finish`, `meetingBrief`, `removeMeetings`를 그 안에 숨김). 이것이 E6의
  Knowledge 묶음 사이클(aichat-split-measure "What would change the verdict" 1)을 끊는 첫 seam이다.

**순서와 이유**
- **E5a protocol + RunHost 측정**: 실행 파일들이 Discussion.swift·ChatRecords.swift에서 쓰는 이름을 다시 센다(aichat-split-measure 방법, 이전 53/79).
  `RunHost` 목록을 정하고 Discussion이 따르게 한다(실행은 아직 안 옮김).
- **E5b Meeting**(492줄): 숨은 회의를 Knowledge·ProjectMemory가 쓰고, 회의 안 회의(`holdMeeting`)가 있어 seam의 가치가 가장 크다.
  `MeetingRunner`도 여기서. Meeting.swift의 `extension Discussion` 안에 public `Discussion.meets(_:)`·`autoPicked(_:picks:)`(docs/api)가 있으니,
  I5를 지키려고 이 둘은 Discussion.swift 본체로 옮긴다(이름·인자 그대로, S1 변화 0). 회의는 `runDebate`를 부른다(Meeting 157행,
  KnowledgeReview 1068행, ProjectMemoryCleanup 75행): E5b에서는 `RunHost`의 `runDebate` 줄로 지금 함수를 부르고, E5c1이 그 줄을 `DebateRun`으로 바꾼다.
  **E5b 끝(2026-12-29, `MeetingRun`·`MeetingRunner` `2d9f66be` → `HeldMeetingRun` `e05b3d2f`)**: `holdMeeting`(Discussion.swift 본체)은 팀·숨은 방·worker·
  새 `TurnContext`(models·자식 토큰·heldBy)·brief·카드를 만들고 `HeldMeetingRun.run`을 그 worker에서 시작한다. run·`close`는 `TurnContext`와 `RunHost`
  (`runDebate`·`changeTurn`)만 쓰고, RunHost는 그대로 11줄. 계산은 `MeetingRun` static(`turnsPerAI`·`source`·`most`·`autoTeam`·`brief`·`values`·
  `finalPrompt`, 옛 `meeting*` 이름), `prepareMeeting`은 `MeetingRunner`가 `MeetingRun.values`로 직접. 채팅 상태 함수(`meetingMembers`·`autoAllowed`·
  `openMeeting`·`meetings(of:)`·`meetingRunning`·`childrenShown`·`childWorking`·`toggleChildren`·`removeMeetings`·`heldTeam`)와 public `meets`·`autoPicked`는
  Discussion.swift 본체("MARK: Meetings")로. Meeting.swift `extension Discussion` 2 → 0, 단어 `Discussion` 11 → 8, E2 `own` 줄 23 → 22.
- **E5c1 Debate·Vote**: 같은 토론 틀(발언 순서, 발언 길이, adversarial)을 나눠 쓴다. **E5c2 Collaboration·Sequential·옛 mode 1**.
  **E5c1 끝(2026-12-29)**: `struct DebateRun`(Debate.swift: `run` = `discuss`, 회의는 결과를 돌려받는 `discuss`를 직접)과 `struct VoteRun`
  (Vote.swift, `endVote`는 그 private 메서드). 둘 다 `TurnContext`와 `RunHost`만 쓰고 멈춤은 `turn.cancellation`만 본다(따로 받던 `cancellation` 인자
  삭제; startTurn·MeetingRun·HeldMeetingRun·MeetingRunner 모두 같은 토큰을 이미 turn에 둠. 리뷰: 같은 이유로 `MeetingRun.cancellation`·
  `HeldMeetingRun.token`도 삭제, MeetingRun의 멈춤 표시는 `turn.cancellation`). 토론 틀 계산은 `DebateRun` static(`namedFirst`·
  `speakerKeys`·`leastSpoken`·`debateContext`·`searchRule`·`localSearchRule`·`searchNote`, VoteRun도 `debateContext`), 발언 prompt
  (`speechPrompt`·`localSpeech`)는 DebateRun 메서드. 토론만의 것이 아닌 `isOutOfUsage`·`errorHandoffs`·`errorTriage`(Solo·ProjectChat)·`aiNames`
  (Solo·RemoteChats)와 채팅의 멈춤 버튼 `stopDebate`는 Discussion.swift 본체로(이름 그대로). startTurn 가지는 순서 그대로 `VoteRun(…).run`·
  `DebateRun(…).run(…, host: worker)`. **RunHost 11 → 13**: 임시 `runDebate` 줄 삭제, `requestDebate`(채팅의 모델 호출: Enterprise·picks·세션)·
  `sharePictures`(앞 발언자 그림을 뒤 발언자에게)·`pictureRule`(채팅의 그림 담당) 추가(E5c2 Collaboration은 자기 호출을 유지해 쓰지 않음). 기본값은 RunHost extension.
  Debate·Vote `extension Discussion` 1+1 → 0, 단어 `Discussion` 5→9·1→2(static 참조 `Discussion.describe`·`transcript`·`headlineRule`·
  `isOutOfUsage`·`aiNames`가 늘어난 것; 인스턴스 접근은 0), E2 `own` 줄 22 → 20.
  **E5c2 끝(2026-12-29)**: `struct CollaborationRun`(Collaboration.swift; 모델 호출 `call`과 결과 폴더 `directory`는 그 private 메서드·static)과
  새 파일 LegacyRun.swift의 `struct LegacyRun`(옛 mode 1: `askAll`은 그 메서드)·`struct SequentialRun`(옛 mode 2: `proposedOrder`는 그 static)
  (LegacyRun.swift·`turn.answer`는 8-2에서 삭제).
  셋 다 `TurnContext`와 `RunHost`만 쓰고, Collaboration의 멈춤은 `turn.cancellation`(startTurn이 같은 토큰을 이미 turn에 둠). 옛 모드의
  `request`는 `LegacyRun.request`(static, SequentialRun도 부름)로 `turn.answer`를 부른다(worker의 turn에는 늘 있음; Discussion의 `request`는 삭제).
  Collaboration은 E5c1의 예상과 달리 `requestDebate`를 쓰지 않는다: 호출 종류 `.collaboration`·effort·읽기 전용 여부가 달라 prompt·동작을 그대로
  두려고 자기 `call`을 유지. 결과 열기 `openArtifact`(NSWorkspace, 화면 일)는 실행이 아니라 그 버튼이 있는 `TurnView`의 private 함수로.
  startTurn 가지는 순서 그대로 `CollaborationRun`·`SequentialRun`·`LegacyRun(…).run(…, host: worker)`. **RunHost 13 → 15**: `permits`(세 실행이
  호출 전에 채팅의 Enterprise 검사)·`sessionNote`(협업 세션이 툴바 아래에 쓰는 한 줄). Collaboration `extension Discussion` 1 → 0,
  E2 `own` 줄 20 → 19, data_folder_rule 23 블록.
- **E5d 위임 → `SplitScheduler`**: `openSubRoom`·`queueSub`·`drainSubs`·`checkJoin`·`splitTurnEnded`·`stopSplits`와 `splitRecords`·`splitPlans`.
  카드·사이드바 화면(SubRoomViews, AgentRooms)은 `discussion`을 받는 View로 바꾸거나, 길면 E2 목록에 남기고 7.1에 적는다.
  **(1/2) 끝(8-3)**: 새 파일 SplitScheduler.swift의 `final class SplitScheduler`(host는 weak `SplitSchedulerHost`, 10줄: `conversations`·
  `navigation`·`runningRooms`·`stoppingRooms`·`importingMaterials`·`conversation`·`change`·`startTurn`·`runToken`·`splitCard`; RunSchedulerHost는
  넓히지 않고 `splitTurnEnded` 대신 `splits` 하나). Discussion은 `lazy var splits`(`scheduler`처럼 host만, `precondition`). 옮긴 것:
  `openSubRoom`·`queueSub`·`drainSubs`·`splitTurnEnded`·`stopSplits`·`stopSub`·`checkJoin`과 `subWaiting`·`joinWaiting`(이름 그대로, 부르는 곳은
  `splits.xxx`; 화면·휴대폰이 부르는 public 이름이 없어 Discussion 전달 줄은 안 남김). 함수 안의 `host == nil` 검사는 SplitScheduler가 host에만
  있어서 뺌. **`splitRecords`·`splitPlans`는 Discussion에 남김**: 화면 5곳(SubRoomViews·ChatSidebar·SidebarFeed·Inbox·RemoteChats)과
  ChatGoal·ProjectChat이 Discussion의 `@Published`로 보고, 채우는 쪽(`watchSplits`의 SplitStore 알림, 위임 도구의 승인 카드)도 화면 상태라
  실행 조정과 따로다. 옮기면 ObservableObject 전달만 늘고 얻는 것이 없어서, 8-4(카드·복구·버리기)에서 남은 `extension Discussion`과 함께 다시 본다.
  남은 것(8-4): Delegate.swift의 `subTeam`·`splitCard`·`resumeSplit`·`canRestart`·`canResume`·`discardSplit(Later)`·`cleanupSplits`·`recoverSplits`·`note`,
  static `subNote`·`delegateNote`·`subQuestion`, module_extensions.txt의 Delegate `own` 줄.
  **(2/2) 끝(8-4)**: Delegate.swift의 `extension Discussion` 0, E2 `own` 줄 19 → 18(Delegate 줄 삭제, 가드 hash 갱신), data_folder_rule 21 블록.
  SplitScheduler로(이름 그대로, 부르는 곳은 `splits.xxx`): `splitCard`·`resumeSplit`·`canRestart`·`canResume`·`discardSplitLater`·`recoverSplits`·
  `note`(private), 위임 도구 `open`의 화면 쪽(숨은 채팅·승인 카드·줄 서기)을 묶은 새 `openSplit`, 그리고 SubRoomViews에서 `messageSub`·`cancelSub`
  (줄 서기·멈춤이라 실행 쪽; 카드·위임 도구·`askAgain`이 부름). host를 안 쓰는 것은 static: `subTeam(_:asker:model:allowed:)`(계산만; 위임 도구가
  `host.model`과 `autoAllowed`를 넘김), `discardSplit`(테스트도 `SplitScheduler.discardSplit`), `cleanupSplits`(push 뒤 ProjectChat의 worker가 부르는데
  worker에는 `splits`가 없음). AI에게 주는 글 `subNote`·`delegateNote`·`subQuestion`은 `Split` static(ProjectChat은 `Split.subNote` 등; 글은 그대로).
  `SplitSchedulerHost` 10 → 11줄: `splitCard`가 빠지고(이제 SplitScheduler 자신) `changeTurn`·`enqueue`가 들어옴. 시작 때 복구는 `splits`를 main
  thread(init)에서 만든 뒤 큐에 넘긴다(lazy 생성이 다른 thread에서 일어나지 않게). 옛 `[weak self]`처럼 채팅이 이미 없으면 건너뛰고, 있으면 검사하는
  동안 잡아 두며, `splitCard`도 host를 카드가 저장될 때까지 잡는다(`noticed`만 저장되고 카드가 빠지는 일 없게; 리뷰 지적).
  위임 도구: `open(…, splits: SplitScheduler)`(Discussion 대신; 도구 thread에서 `onMain { host.splits }`로 받음). `DelegateLink.host`는 Discussion으로
  남김: `call`이 `conversation`·`label`·`model`·`autoAllowed`·`runningRooms`·`splitPlans`(승인 대기 카드, 화면 상태)·`splits`를 쓴다. 좁히면
  SplitSchedulerHost보다 넓은 둘째 host protocol이 생기고 그 대부분이 화면·계정 쪽이라, 실행 조정(SplitScheduler)과 섞이지 않게 그대로 둔다.
  **남는 화면 `own` 줄 2개(7.1)**: SubRoomViews.swift — `watchSplits`(SplitStore 알림 → `splitRecords`)·`openSplits`·`subLink`·`approvalHome`(public)·
  `gatheredApprovals`·`splitBadge`·`doneEnds`·`splitSeen`·`subRooms`·`part`·`allowForSplit`. 모두 Discussion의 `@Published`(`splitRecords`·`splitPlans`·
  `conversations`)를 읽거나 화면 상태를 바꾸고 사이드바·Inbox·휴대폰·ChatGoal이 `discussion.`으로 부른다. SplitScheduler로 옮기면 그 `@Published`를
  host protocol로 다시 넘겨야 하고 View는 여전히 Discussion을 observe해야 해서 얻는 것이 없다. AgentRooms.swift는 위임이 아니라 Claude 자신의
  subagent 기록(`agentProgress`, RunHost 줄)이라 E5d 밖. 두 줄의 이유 글은 가드 hash 대상이라 그대로 둔다.
- **E5e1 Solo의 실행 아닌 helper 빼기**: Solo.swift의 화면·설정 함수와 `spaceLock` 등(약 25개, 실행이 아님)을 그 주인 파일·타입으로. 실행을 옮기기 전에
  실행 아닌 것부터 뺀다. **E5e2 `SoloRun`**: `runSolo`와 Solo 전용 실행 helper. ProjectChat의 Solo 경로(`runProjectSolo`)와 `Route.digestOpinions`는
  SoloRun이 부르는 함수로 남긴다(ProjectChat·Route의 확장은 7.1).
  **E5e1 끝(2026-12-29)**: 실행이 아닌 것을 주인에게. 계산만 하는 static은 값 타입으로: `ChatMembers`(`migrated`·`oneLocal`·`localReviewer`·
  `autoReviewers`·`handPickedLocal`), `Mentions`(`picked`·`initials`·`typed`·`offered`·`matches`), ChatFiles.swift의 `ChatFolders`(`folder`·`listing`)와
  `ChatStateFiles`(`folder`·`stateFile`·`historyFile`·`load`·`save`·`extract`·`rule`, 문턱 값 셋), `ChatModelChoices.picturePrefix`·`pictureModel`.
  화면·휴대폰이 부르는 설정 변경과 조회(`soloNext`·`memberIDs`·`settleMembers`·`autoOff`·`standingMembers`·`crew`·`chatPicks`·`picturePick`·
  `pickAccountAuto`·`toggleMember`·`pickAccount`·`pickModel`·`pickEffort`·`openChatFolder`·`soloBinding`·`linkedProject`·`lastResort`·`mentionCandidates`)는
  `configure(room:)`와 `model`을 쓰므로 ConversationStore가 아니라 Discussion.swift 본문(MARK: The chat's folder, members and picks). 답의 Space
  (`spaceRule`·`deliverSpaceBuild`·`syncSpaces`·`spaceDrawers`·`drawSpacePictures`)와 Space 잠금(`spaceLock`·`fillSpaceLocks`·`spaceWorkers`·`refineAccount`)은
  SpaceView.swift의 한 `extension Discussion`으로(Solo의 둘째 블록 삭제, data_folder_rule 22 블록). `extension SpaceStore`의 `syncLibrary`는
  허용 목록(해시된 guard) 줄이 Solo.swift를 가리켜 Solo.swift에 남김. 공개 이름(`fillSpaceLocks`)과 S1은 그대로, 새 `own` 줄 없음.
  Solo.swift의 `extension Discussion`에 남은 것: `runSolo`·`endSolo`와 그 답의 지시·문맥을 만드는 helper(`soloInstruction`·`composeInstruction`·
  `briefPrompt`·`soloContext`·`soloPrevious`·`soloAsked`·`historyNote`·`memoryRule`·`projectMemoryRule`·`lastQuestion`·`smallLocal`·
  `asksAboutYouTube`·`localWorkNote`·`localCheckNote`·`fullAccessNote`·`soloTimeout`·`stamps`·`changes`): ProjectChat의 Solo 경로·토론·Route도
  부르는 것이 있어 E5e2(`SoloRun`)가 함께 정한다.
  **E5e2 끝(2026-12-29)**: `struct SoloRun: ChatRun`(Solo.swift; 필드 config·mentions·pickedBy·reviewers·cancellation·id·index·extra). `run`은
  옛 `runSolo` 본문 그대로이고 `TurnContext`와 `RunHost`만 쓴다. `cancellation`은 필드로 남김: 옛 모드에서는 `worker.runCancellation`
  (= `turn.cancellation`)이 nil이라 Stop 토큰을 따로 받는다. `endSolo` → `SoloRun.end(…, host:)`(static, startTurn·Route.answerBusy도),
  Solo만 쓰던 `syncSpaces`는 SpaceView에서 SoloRun private static으로. 계산만 하는 것은 SoloRun static: `previous`·`asked`·`context`·
  `timeout`(옛 `soloPrevious`·`soloAsked`·`soloContext`·`soloTimeout`), `briefPrompt`(짧은 prompt 계산)·`historyNote`·`composeInstruction`·
  `ProjectPart`·`stamps`·`changes`·`asksAboutYouTube`·`localWorkNote`·`localCheckNote`·`fullAccessNote`(ProjectChat·테스트는 `SoloRun.`으로).
  계정 고르기의 계산은 Discussion static으로(동작 그대로, 인스턴스 함수는 그것을 부름): `configuration(of: Conversation)`·
  `soloNext(_:model:)`·`autoOff(_:)`·`lastResort(_:usage:excluded:)`·`canRequestInput(_:room:)`, `saveState`는 `static …(host:)`.
  startTurn의 Solo 가지 넷(@ 의견, 판정한 의견·작업, @·한 명)은 if 사슬 순서 그대로 `SoloRun(…).run(turn, …, host: worker)`.
  **RunHost 15 → 24**: `runProjectSolo`·`digestOpinions`(ProjectChat·Route는 7.1, SoloRun이 부르는 함수로 남음),
  `soloInstruction`·`briefPrompt`(채팅 상태: 폴더·멤버·picks·Space·메모리·ask_ai를 읽음, ProjectChat도 부름), `agentProgress`·
  `screenAnswer`·`notePeerOutcome`·`deliverSpaceBuild`(host 채팅의 기록·Mac 제어 Stop·ask_ai 결과·Space 카드), `lock(of:)`(지금 저장된
  잠금, 없는 채팅은 아무에게도 안 잠김). Solo.swift에는 `extension Discussion`이 하나 남는다: 실행이 아닌 지시 만들기(`soloInstruction`·
  `briefPrompt`·`smallLocal`·`lastQuestion`·`memoryRule`·`projectMemoryRule`). 채팅 상태를 넓게 읽고 ProjectChat·테스트가 채팅에서 부르므로
  `own` 줄은 유지(이유 글은 가드 hash 대상이라 그대로; 바꾸려면 사용자 승인). E2 `own` 줄 19 그대로, 단어 `Discussion` 2 → 25(static 참조만).
- **라운드 7 상태(2026-12-29)**: 끝. E5b·E5c1·E5c2·E5e1·E5e2로 `startTurn`의 모든 가지가 `ChatRun` 값이다(MeetingRun·DebateRun·VoteRun·
  CollaborationRun·SequentialRun·LegacyRun·SoloRun, HeldMeetingRun; SequentialRun·LegacyRun은 8-2에서 삭제). 다음은 **라운드 8**: E5d `SplitScheduler`(위임), E5f `GoalScheduler`(Goal).
  둘은 `ChatRun`이 아니므로 `RunSchedulerHost`(E4d) 위의 조정자로 둔다. 라운드 8 순서와 같이 하는 수정은 7.2.
- **E5f Goal → `GoalScheduler`**: `goalAfterRun`·`resumeGoal`·`pauseGoal`·`continueGoal`·`dropGoal`. Goal은 Solo 위에서 도는 루프라 Solo 뒤.
  **끝(8-8)**: 새 파일 GoalScheduler.swift의 `final class GoalScheduler`(host는 weak `GoalSchedulerHost`). Discussion은 `lazy var goals`
  (`scheduler`·`splits`처럼 host만, `precondition`). 옮긴 것(부르는 곳은 `goals.xxx`): `afterRun`(옛 `goalAfterRun`, RunScheduler.runFinished가
  `host.goals.afterRun`으로; RunSchedulerHost의 `goalAfterRun` 줄은 `goals` 하나로 바뀜)·`resume`·`resumeAtLaunch`(Discussion init이 부름)·
  `pause`·`goOn`(옛 `continueGoal`: `continue`는 Swift 예약어)·`drop`·`todoHolds`·`cardsAbove`(옛 `cardsAboveGoal`), `holdingTodo`는 TodoStore만
  읽어 static(Goal 카드·휴대폰 값도 `GoalScheduler.holdingTodo`). 지연 값 셋은 `GoalScheduler.resumeDelay`·`launchDelay`·`resetMargin`(테스트도).
  화면·휴대폰·main이 부르는 public 이름이 없어(Goal 카드는 AIChat 안의 View) Discussion 전달 줄은 안 남김, S1 변화 0. 함수 안의 `host == nil`
  검사는 GoalScheduler가 host에만 있어서 뺌. `acquireWaiting`(잠금 기다리기)은 Goal 전용이 아니다: startTurn의 작업 경로(판정한 작업·@ 한 명)
  모두가 잠금을 이것으로 잡고, 기다리는 것만 goal일 때(`waitBusy`)다. 그래서 `RunScheduler.acquireWaiting(…, host: RunHost)` static으로
  (기다림 간격 `RunScheduler.lockWaitStep`, 상태 글은 그대로). `GoalSchedulerHost`: `conversations`·`runningRooms`·`importingMaterials`·`model`·
  `splits`(빈 자리 셈)·`conversation`·`change`·`configuration(of:)`·`startTurn`, 그리고 `cardsAbove`만 쓰는 화면 값 `splitPlans`·`steering`·
  `gatheredApprovals`·`openSplits`. ChatGoal.swift `extension Discussion` 1 → 0, E2 `own` 줄 17 → 16(ChatGoal 줄 삭제, 가드 hash 갱신),
  data_folder_rule 19 블록. 테스트 `testChatGoal`(안에서 `testTodoGoalItems`)·`testTodoGoal`·`testTodoRunModes`·`testFullAuto`·`testTodoStartRace`·
  `testQueuedMessages`·`testGoalAutoNext`·`testStartTurn`·`testProjectWork`(명령 test-only-8-8)와 전체 run_mode2.
- 각 단계 끝: 그 파일의 E2 `own` 줄 삭제.

**테스트**
- E5b: `testAutoMeeting`, `testMeetingTool`, `testMeetingFold`, `testKnowledgeReview`, `testProjectMemoryCleanup`, `testCollabLog`.
- E5c: mode2.swift 위쪽 토론·투표·순서 사례(mode 2·3·4), `testCollabLog`, `testOpinionDigest`.
- E5d: `testDelegate`, `testAgentRooms`, `testSubRoomScreens`, `testSubTrees`, `testTodoSplitExecution`, `testTodoSplitTool`.
- E5e: `testStartTurn`, `testSoloContextGrows`, `testPeerReview`, `testChatThroughCLI`, `testRouteJudged`, `testPickedRoute`,
  `testLocalLeadPicked`, `testQueuedMessages`, `testFailureRecovery`, `testSpace`(spaceLock).
- E5f: `testChatGoal`, `testTodoGoal`, `testTodoRunModes`.
- 매번 전체 run_mode2.

**위험**
| 위험 | 대비 |
|---|---|
| `RunHost`가 커져 Discussion 전체를 다시 감쌈 | 한 실행만 쓰는 줄은 역할별 host protocol로, 계산만 하는 것은 static으로 뺀다 |
| 실행 고르는 if 사슬의 조건 순서가 바뀜 | 사슬은 그대로 두고 각 가지의 호출만 바꾼다. `testStartTurn`·`testRouteJudged`·`testPickedRoute` |
| 취소·멈춤 전달(`runCancellation`, `stoppedBy`)이 빠짐 | `TurnContext.cancellation`만 쓰게 하고, mode2의 "stopped" 사례(8-2부터 mode 1 토론)와 Goal 멈춤 테스트 |
| 위임의 화면 확장은 실행이 아니라서 안 줄어듦 | 남는 `own` 줄은 이유와 함께 목록에 남긴다 |

### 7.1 E5 뒤 남는 것 (이 문서 범위 밖, 후보)
- worker Discussion을 `TurnContext` + `ChatRun` 실행자로 바꾸기(`Discussion(workerFor:)` 없애기).
- 실행이 아닌 `extension Discussion`(Route, ProjectChat, Peer, Attachments, Enterprise, ChatTools, ChatFind, ChatSearch, SidebarProjects,
  ProjectCreate, SpaceView, RoomDocuments, TodoChatsApp, DeviceSync)을 자기 타입으로. DeviceSync는 aichat-split-measure "Sync" 3번과 같다.
  Route·ProjectChat(8-7 뒤): 실행은 값으로 나갔다(`ProjectSoloRun`·`OpinionDigest`, 7.2 5번). 남은 것은 실행이 아니다. ProjectChat은 TODO 열기,
  승인 채팅 이름, 프로젝트·문서 프로젝트 연결, 채팅 옮기기, full auto 켜기, 메모리 범위 확인(`projectWorkMemoryScope`, SoloHost로 부름)과
  static(`usableAgain`, 지시 글 넷). Route는 판정(`routeJudgeFor`·`judgeName`·`decideRoute`·`routeNote`), busy 카드(`answerBusy`는 읽기 전용
  계획 답 하나를 SoloRun으로 돌리고 카드를 붙임, `busyToTodo`·`busyLater`·`busyRunNow`·`busyCancelTodo`), 다시 하기(`rerun`·`retry`·
  `retryAnswer`), 요약 접기(`setAnswersOpen`). 모두 채팅 목록·화면·판정을 읽어서 `own` 줄 둘은 남긴다(이유 글은 가드 hash 대상이라 그대로:
  "project solo run", "opinion digest helpers"는 8-7 전 이름).
- 위임 화면(E5d 뒤): SubRoomViews.swift의 `extension Discussion`(위임 기록을 읽는 화면 함수와 `allowForSplit`)과 AgentRooms.swift(Claude의 subagent
  기록). `splitRecords`·`splitPlans`를 화면용 ObservableObject(예: `SplitBoard`)로 따로 두면 SubRoomViews의 읽기 함수가 그 타입으로 갈 수 있다.
  `DelegateLink.host`(Discussion)를 좁히는 것도 그때 같이 본다(이유는 7 E5d (2/2)).
- **라운드 16 기준 E2 `own` 16개와 이유**. 모두 실행이 아니다(실행 파일의 줄은 다 빠짐, I2). 가드의 이유 글은 hash 대상이라
  그대로 두고, 지금 이유는 여기 적는다.
  | 파일 | 남은 것 | 남는 이유 |
  |---|---|---|
  | AgentRooms | `agentProgress`·`recordAgent`·`agentRunning`·`agentRooms` | Claude subagent 기록을 host 채팅에 쓰고 사이드바가 읽음(SoloHost `agentProgress`) |
  | Attachments | 그림 첨부·붙여넣기·지우기, `selectImageLeader`, `requestDebate`, 작업 폴더 수준·Undo | 입력창의 `@Published` 상태(`pendingImages`)와 채팅 모델 호출(RunHost `requestDebate`: Enterprise·picks·세션) |
  | ChatFind | 채팅 안 찾기, 턴으로 이동 | `navigation`과 대화 목록을 같이 읽는 화면 동작 |
  | ChatSearch | `openResult` | 사이드바 검색 결과를 열기: 화면 이동 |
  | ChatTools | 도구 연결·재개 요청 전달·실패 표시 해제 | 채팅 목록과 화면을 연결한다. 종료 알림, 중복 방지와 대기는 `JobWakes`가 맡는다 |
  | DeviceSync | 다른 Mac 채팅 열기·이어 하기·공유 선택 | 채팅 목록과 화면을 바꾼다. 저장 상태는 `ChatStateTurn`, 새 대화 변환은 `SyncSnapshot`이 맡는다 |
  | Enterprise | `lock`·`permits`·잠금 바꾸기·`memoryLock` | 채팅의 Enterprise 잠금 확인과 카드(RunHost `permits`, SoloHost `lock(of:)`) |
  | Peer | `PeerHost` 연결·저장된 대화 조회·카드 제목 | 검수는 `PeerReview`가 실행한다. 여러 화면이 제목 규칙을 공유한다 |
  | ProjectChat | TODO 열기, 승인 채팅 이름, 프로젝트·문서 프로젝트 연결, 채팅 옮기기, full auto, 메모리 범위 | 실행은 `ProjectSoloRun`으로 나감(8-7). 남은 것은 채팅 목록·설정 바꾸기 |
  | ProjectCreate | 프로젝트 만들기·연결 끊기·작업 폴더 바꾸기 | 채팅의 workspace와 잠금을 바꾸는 화면·메뉴 동작 |
  | RoomDocuments | 세션 다시 시작, 자료 고르기·첨부 | 파일 고르기 창과 채팅 세션 |
  | Route | 판정, busy 카드, 다시 하기, 요약 접기 | 채팅 목록·화면·판정을 읽음(위 Route·ProjectChat 항목) |
  | SidebarProjects | `openBoard`·TODO 패널 | 창의 화면 상태(`viewingBoard`, public) |
  | SpaceView | Space 열기·만들기·고치기, 답의 Space, Space 잠금 | Space 화면 동작과 다른 채팅을 읽는 잠금(E5e1) |
  | SubRoomViews | 위임 카드·`allowForSplit`·조회 전달 | 승인과 화면 동작은 채팅이 맡고, 위임 기록과 계획 관찰 및 조회는 `SplitBoard`가 맡는다 |
  | TodoChatsApp | `TodoChats` 따르기 | TodoScheduler(AIProjects)의 seam: Discussion이 그 protocol을 따름(P0) |


### 7.2 라운드 8 순서 (2026-12-29, 라운드 7 검토 뒤)
라운드 7 검토에서 나온 수정과 E5d·E5f를 한 줄로 묶었다. 사용자 결정(2026-12-29): RunHost 숫자 상한 삭제(역할별 host로 대신),
옛 mode 1·2 삭제, `syncLibrary`를 SpaceView.swift로(가드 허용 목록 변경, 이번 commit에서 함).
1. **8-1 실행 끝 보장(A1~A4)**: `startTurn`이 `run.run` 뒤 finish가 안 불렸으면 부름(`TurnContext` 표시), `finish`는 받은 `id`로 끝냄,
   `host == nil` 끝 처리는 `scheduler.runFinished` 하나로, `lazy var scheduler`의 `assert` → `precondition`. 로컬 `scheduler` 이름(TodoScheduler)은 `todos`로.
   끝(743648d): `TurnShared.end()`로 finish는 한 번만, `runAnswer(on:)`가 run 뒤 끝 안 낸 실행을 끝냄(모든 run은 동기라 이른 끝 없음), host가 사라진 worker는 `isWorker`로 아무것도 안 끝냄.
2. **8-2 옛 mode 1·2 삭제(C1·C2·C3)**: `modernModes`·`SequentialRun`·`LegacyRun`과 그 테스트, SoloRun의 `cancellation` 필드(→ `turn.cancellation`),
   실행 고르기를 순수 함수로.
   끝: 먼저 확인 — 앱에서 `modernModes`를 false로 만드는 곳 없음(대입은 테스트만), 저장된 mode는 모두 `configuration(of:)`의 이주(modeVersion
   nil → mode 1·v2, 그 뒤 `availableModes`)를 거침(startTurn·pickTeam·RemoteChats·ChatTools·ChatGoal; DeviceSync `mode()`·`continueFromDevice`도 v2).
   `modernModes`·LegacyRun.swift(`LegacyRun`·`SequentialRun`)·`TurnContext.answer`·`Discussion.answer`(옛 mode만 부름) 삭제, 옛 mode 1 요약
   (`summary`) 조립과 `useClaude/useCodex/useGemini` 기본 팀 가지도 삭제(필드는 테스트가 써서 남김). SoloRun의 `cancellation` 필드 → run 안에서
   `turn.cancellation`. `Discussion.runChoice(meeting:pickedOpinion:solo:sorting:mode:) -> RunChoice`(순서 그대로) + `switch`, 팀 모드의 `lock()`은
   switch 앞 한 번, SoloRun의 beginPeer/endPeer는 `withPeer` 하나. 테스트: 옛 mode 2 순서 사례 삭제, 옛 mode 3 토론 사례(같은 `DebateRun`)는 mode 1로,
   옛 1↔2 전환 사례는 새 mode 1↔2로, 안 불리던 `chat.answer` 고정(phone·unread)은 `onWorkspace`로, `testRunChoice` 추가.
3. **8-3·8-4 E5d `SplitScheduler`**: 위 E5d.
   끝: 8-3(9f070afb) 실행, 8-4 카드·이어하기·버리기·정리·복구와 `messageSub`·`cancelSub` → SplitScheduler, 글 셋은 `Split` static, 위임 도구 `open`은
   SplitScheduler를 받음. Delegate.swift `extension Discussion` 0, Delegate `own` 줄 삭제(19 → 18). 남은 화면 `own` 줄: SubRoomViews(Discussion의
   `@Published` 위임 기록을 읽는 화면 함수)·AgentRooms(위임 아님) — 이유는 7 E5d (2/2)와 7.1.
4. **8-5 역할별 host(B2·C5)**: `RunHost`(공통) + `SoloHost: RunHost`(Solo·프로젝트 전용 9줄), `sessionNote` 쓰기는 함수로.
   끝: 사용처 표(HEAD be65f377, `rg 'host\.<이름>'`, RunHost로 받는 곳만: 실행 값 + `RunScheduler`(`RunSchedulerHost: RunHost`)·`MeetingRunner`·
   `Discussion.saveState`). Solo = SoloRun, Deb = DebateRun(토론, `MeetingRun`·`HeldMeetingRun`·`MeetingRunner`가 회의로도 부름).

   | 요구사항 | 쓰는 곳 | 둔 곳 · 이유 |
   |---|---|---|
   | `changeTurn` | 전부 | RunHost |
   | `finish`, `label` | HeldMeetingRun 빼고 전부(HeldMeetingRun은 `changeTurn`만 직접, 나머지는 안의 DebateRun) | RunHost |
   | `requestDebate` | Deb·Vote·Solo | RunHost |
   | `collectPictures` | Deb·Solo | RunHost |
   | `permits` | Collab·Solo | RunHost |
   | `soloBinding` | MeetingRun·Solo | RunHost |
   | `change` | Solo·RunScheduler·`saveState`(Solo가 부름) | RunHost: 실행 밖 둘이 RunHost로 받음 |
   | `model`, `conversation` | Solo·RunScheduler | RunHost(애매): 실행 중엔 Solo만 쓰지만 RunScheduler가 RunHost로 읽고, 읽기 전용 채팅 값이라 남김 |
   | `sharePictures`, `pictureRule` | Deb만 | RunHost(애매): DebateRun은 토론과 회의 셋(MeetingRun·HeldMeetingRun·MeetingRunner)이 같이 쓰는 실행이고, 이번 범위(Solo 역할)에서 DebateHost는 만들지 않음 |
   | `sessionNote` → `noteSession(_:)` | Collab만 | RunHost(애매): 화면 한 줄 쓰기 함수 하나라 CollaborationHost를 따로 두지 않음. C5: 쓰기는 함수로, 실행은 읽지 않아 읽기 속성 없음 |
   | `models` | 없음(실행은 `turn.models`, E3) | 삭제: Discussion의 속성은 그대로 |
   | `changeWriting` | Solo만 | SoloHost(9줄 목록 밖이던 10번째: 쓰는 중인 답 저장은 Solo만) |
   | `runProjectSolo`, `digestOpinions`, `soloInstruction`, `briefPrompt`, `agentProgress`, `screenAnswer`, `notePeerOutcome`, `deliverSpaceBuild`, `lock(of:)` | Solo만 | SoloHost(8-6에서 앞의 둘 → `promptInput`, 8-7에서 `runProjectSolo`·`digestOpinions` 삭제, 5번) |

   RunHost 기본 구현(`changeTurn` save 없음, `finish` error 없음, `requestDebate`·`pictureRule` 짧은 꼴)은 모두 공통 줄의 것이라 그대로.
   SoloRun은 `run(…, solo: SoloHost)`가 본체이고 startTurn(`withPeer`)·`Route.answerBusy`가 Discussion으로 부른다. ChatRun의 `run(…, host: RunHost)`는
   SoloHost로 바꿀 수 있을 때만 본체로 넘기고, 아니면 오류로 끝낸다(지금 그렇게 부르는 곳 없음). Debate·Vote·Collaboration·Meeting·HeldMeeting은
   `host: RunHost`만 받으므로 SoloHost 이름은 컴파일이 막는다. 테스트에 RunHost를 따르는 가짜는 없음(`Unfinished: ChatRun`은 실행 가짜라 그대로).
5. **8-6·8-7 프로젝트 실행 값(B1·B6)**: `runProjectSolo`·`digestOpinions`를 값으로(`ProjectRun`은 AIProjects에 이미 있는 이름이라 다른 이름),
   ProjectChat·Solo의 겹치는 지시 조립을 하나로, Solo.swift의 남은 `extension Discussion`(지시 만들기)을 정리.
   **8-6 비교(HEAD 2056c3ac, 바꾸기 전)**: 지시를 만드는 곳은 셋. Solo 한 AI(Solo.swift 476~513), Solo @ 여럿(326~370, AI마다), 프로젝트
   (ProjectChat.swift `runProjectSolo`의 `attempt`, 758~771, 시도마다). 줄 순서대로:

   | 단계 | Solo 한 AI | Solo @ 여럿 | 프로젝트 |
   |---|---|---|---|
   | 1 기본 지시 | `soloInstruction`(project nil, helper=유튜브 찾기, spaceRule true) | 같음, spaceRule은 첫 AI만, 둘째부터 도구는 `sideView` | 같은 함수, `ProjectPart`(root·fullAuto·AGENTS/CLAUDE 규칙·folderless·documents), helper "" |
   | 2 묻기 규칙 | `offersRequest`면 `ChatInputRequest.rule` | 같음 | 같음 |
   | 3 호출한 쪽 글 | `extra`(프로젝트 채팅의 의견: 읽기만) | 같음 | `extraNote`(TODO·Route 글) |
   | 4 그 길만 | 끊긴 답 이어 쓰기 블록, `errorTriage(todo: false)` | 여럿이 동시에 답함, 둘째부터 "파일은 첫 AI가" | 로컬 모델이면 `localWorkNote` |
   | 5 채팅 상태 | `keepState`면 `ChatStateFiles.rule` | 같음(첫 AI만) | 같음 |
   | 6 그 뒤 | 없음 | 없음 | Goal 글(`goalOn`), `[Verified app checkpoint…]` + checkpoint + 시도별 extra(리뷰 결과 등) |
   | 7 짧은 prompt | `briefPrompt` | 같음(답 스레드 안에서) | 같음 + 로컬이면 `"\n\n" + localWorkNote` |
   | 8 보내는 글 | `brief ?? context(rules, asked) + "\n[SOLO TURN]\n" + 지시` | 같음 | 같음, transcript는 Goal 읽기(`goalRead`)를 붙인 것 |
   | 9 새 세션 | brief 없을 때 `context(rules, 새 transcript) + "\n[SOLO TURN]\n" + 지시` | 같음 | 같음(+`goalRead`) |

   같은 것: 1의 함수, 2·3·5의 줄, 7의 함수, 8·9의 조립. 프로젝트만 다른 것은 거의 다 1 안(`composeInstruction`의 project 가지)에 이미 있다:
   여는 문장(Git 프로젝트/문서 프로젝트/폴더 없음), "except the project rules below", `[Project work]` 블록(git_*·project_run·work_plan·stable 승인 카드),
   "Approvals may wait…"(고정 부분), 턴 부분의 FULL AUTO 글 또는 sandbox·`project_run` 승인 글, 끝의 프로젝트 규칙(AGENTS.md 등), 폴더 목록의
   프로젝트 root. 대신 빠지는 것: 새 문서를 채팅 폴더에 저장하라는 줄, CLI 보기 전용 글·full access 글, Spaces 폴더 규칙(`folder:`), `linked`.
   InstructionNeeds는 `project: true`. 그 밖에 프로젝트만의 것은 4·6(로컬 작업 글, Goal, checkpoint)뿐이다.
   **끝(8-6)**: 지시 조립은 `SoloPrompt`(Solo.swift) 한 곳. `init`이 1~3, `keepState(_:)`가 5, `text(_:brief:)`·`fresh(_:brief:)`가 8·9,
   `SoloPrompt.brief`가 7(옛 `briefPrompt`), `SoloPrompt.instruction`이 1(옛 `soloInstruction`). 4·6은 한 길만 쓰므로 부르는 쪽에 남김.
   채팅에서 읽는 값은 `SoloPrompt.Input`(이름, 지금 저장된 채팅 = 마지막 질문·연결 프로젝트·lock·메모리 범위, 이 AI에게 고른 모델, `lock(of:)`,
   켜진 공유 폴더, 그림 규칙, spaceRule, Space 그림 그릴 AI 있음)을 `SoloHost.promptInput(_:chat:spaceRule:)`(Discussion.swift 본체)가 호출마다
   한 번 채운다. 함수로 남긴 셋: ask_ai 규칙(`peerInstruction`: 멤버·세션·사용량·리뷰어, 메시지가 전체 규칙이 필요한지는 지시 안에서 정해짐),
   Space의 lock(`spaceLock`: 다른 채팅을 읽음, Space를 만들 때만), 프로젝트 메모리 lock(`memoryLock`: 프로젝트의 모든 채팅·TODO 목록, Enterprise
   채팅만). 셋 다 채팅의 다른 부분을 필요할 때만 읽어서 값으로 미리 읽지 않았다. `smallLocal`·`memoryRule`·`projectMemoryRule`은 `SoloPrompt`
   static(채팅 값을 받음), `lastQuestion`은 `Input.chat`의 마지막 질문. SoloHost: `soloInstruction`·`briefPrompt` → `promptInput`.
   Solo.swift `extension Discussion` 0, E2 `own` 줄 18 → 17(Solo 줄 삭제, 가드 hash 갱신), data_folder_rule 20 블록. 테스트가 부르던
   `chat.soloInstruction`·`briefPrompt`·`memoryRule`·`projectMemoryRule`은 mode2.swift의 테스트 확장(SoloPrompt + promptInput)으로.
   prompt 비교: `testSoloPrompts`(project_work.swift, 가짜 모델이 받은 prompt: 일반 채팅 두 턴, @ 둘, 프로젝트 full auto 켬·끔, 로컬 모델의 짧은
   prompt, 로컬 모델 프로젝트 작업과 클라우드 검사, 상태가 있는 긴 채팅의 한 AI·@ 둘·프로젝트와 새 세션 prompt)가 바꾸기 전 코드로 쓴 `tools/tests/solo_prompts.golden`(1f841c27, 리뷰 뒤 새 세션 prompt까지 넣어 5062a4b0)과 바꾼 뒤 바이트 단위로 같음.
   명령 test-only-8-6. 8-7: `runProjectSolo`·`digestOpinions`를 값으로.
   **끝(8-7)**: `runProjectSolo` 본문 → `struct ProjectSoloRun`(ProjectChat.swift, 필드 config·mentions·pickedBy·reviewers·id·index·binding·fresh·
   keepState·note, 9-1부터 `run(_:question:history:rules:host: SoloHost)`). 본문은 그대로 옮기고 Discussion 이름만 `host.`로(`[weak self]` →
   `[weak host]`, `canRequestInput`·`autoOff`·`Self.` static은 `Discussion.` static, `sessionNote` 쓰기는 `noteSession`, goal 읽기는 `owner.conversation`
   대신 같은 일을 하는 `savedConversation`). SoloRun은 프로젝트면 `ProjectSoloRun(…).run(…, host:)`. 다른 호출부 없음(TODO 열기는 채팅을 열 뿐).
   `digestOpinions` → `enum OpinionDigest`(Route.swift): `run(…, host: SoloHost)`와 계산 static `timeout`·`writer`·`prompt`·`splitStances`(옛
   `Discussion.digest*`, 테스트도 `OpinionDigest.`로). SoloHost: `runProjectSolo`·`digestOpinions` 삭제, 프로젝트·요약 전용 7줄 추가 —
   `savedConversation`(host의 채팅, main에서 읽음: goal), `chatPicks`, `projectWorkMemoryScope`, `reviewChanges`·`requestedReview`·`markReview`(멤버
   리뷰와 카드, Peer.swift), `peerAnswer`(요약 호출). 숫자 상한 없음. `ReviewFindings`·`ReviewRequest`는 8-7에서 Discussion 안에 뒀고
   9-1에서 Peer.swift 최상위로 옮겼다. ProjectChat·Route의 `extension Discussion`은 실행 없이 남음(7.1), `own` 줄 17 그대로. prompt는 `testSoloPrompts` golden과
   같음. 명령 test-only-8-7.
6. **8-8 E5f `GoalScheduler`**: Goal은 프로젝트 작업 경로 위에서 돌므로 8-6·8-7 뒤.
   끝: 위 E5f. **라운드 8 끝(2026-12-29)** — 0.1을 하나씩 다시 확인:
   - **I2 참**: `rg -l "^extension Discussion" app/modules/AIChat`의 파일과 module_extensions.txt `own` 줄의 파일이 같다(검사 E2·
     data_folder_rule). 실행 파일 Meeting·Debate·Vote·Collaboration·Delegate·ChatGoal(과 Solo)은 `extension Discussion` 0이고 `own` 줄도 없다.
     남은 줄은 실행이 아니고 줄마다 이유는 7.1 표.
   - **I4 부분**: 채팅 목록과 저장은 `ConversationStore`(`store`), 창 상태(찾기·노트 패널·Space 보기 등)는 `ChatNavigation`(`navigation`),
     worker·steer·큐·실행 끝은 `RunScheduler`, 위임은 `SplitScheduler`, Goal은 `GoalScheduler`가 갖는다. Discussion에 남은 상태는 둘이다.
     (1) App·화면이 `@Published`로 보는 public 값(`currentID`·`runningRooms`·`stoppingRooms`·`importingMaterials`·`viewing*`·`boardProject`·
     `hoverKey`): I5는 이름·인자를 지키면 옮기는 것을 막지 않지만(`@Published` 표시는 바뀔 수 있음, docs/api·MODULES.md 갱신),
     옮기면 같은 이름의 public 전달 속성과 바뀜 알림 전달(`store`·`navigation`처럼)이 필요하고 App·화면은 여전히 Discussion을 본다.
     실행 조정과 무관한 화면 상태라 얻는 것이 없어 보류했다. (2) AIChat 화면 값(입력창 `draft`·`pendingImages`·`draftMentions`·`pickedRoute`·
     `attachmentError`, `sessionNote`, `steering`, `splitRecords`·`splitPlans`)과 job wake 기록, worker의 한 답 값(`turn`·`runCancellation`·`steer`·
     `models`). (2)의 화면 값은 View가 Discussion을 observe해서 옮겨도 전달만 는다(E5d와 같은 판단). worker 값은 7.1 첫 항목(worker를 값으로)과 함께.
   - **I6 참**: startTurn은 `Discussion.runChoice(…)` + `switch`로 `MeetingRun`·`DebateRun`·`VoteRun`·`CollaborationRun`·`SoloRun`을 고르고
     (`SequentialRun`·`LegacyRun`은 8-2에서 옛 mode와 함께 삭제), `HeldMeetingRun`은 `holdMeeting`이 연다. 위임은 `SplitScheduler`, Goal은
     `GoalScheduler`. 실행 파일들의 `own` 줄이 빠짐(I2).
   **Discussion에 남은 덩어리**(Discussion.swift 본체, 위에서 아래로): 상태와 세 조정자(`scheduler`·`splits`·`goals`), 그림(그리는 AI·
   `collectPictures`·직접 그림·다시 읽기·`sharePictures`), 채팅 설정(`configuration`·`configure`·mode·멤버 순서), init·worker 복사(`workerCopy`),
   큐(`prepare`·`enqueue`·`flushQueue`·`sendQueueNow`·`editQueued`)와 TODO로 보내기(`sendToTodo`·`markTodoDone`), 멈춤(`stopDebate`·`stop`·
   `cancelAll`), 채팅 목록(`newConversation`·`open`·`rename`·pin·삭제와 끝난 TODO 채팅 정리·`deleteProject`), 보내기(`send`)와 `startTurn`·
   `runChoice`·`pickTeam`, 쓰기(`change`·`changeTurn`·`changeWriting`)와 끝(`finish`·`runAnswer`), 계산 static(`transcript`·`describe`·
   `isOutOfUsage`·`errorTriage`·`recoverInterrupted`·`keepCutOff`), MARK 채팅 폴더·멤버·picks(`soloBinding`·`soloNext`·`memberIDs`·`crew`·
   `chatPicks`·`promptInput`·`pickAccount`·`pickModel`·`lastResort`·`mentionCandidates`), MARK 회의(`meetingMembers`·public `meets`·
   `autoPicked`·숨은 회의 방·`holdMeeting`), MARK 입력창 초안(`RoomDrafts`), 읽음 표시·입력 요청.
   **나중 후보(이번 순서 밖, 라운드 8 검토에서 나옴)**:
   - **B4** run 파일의 `Discussion.xxx` static 호출을 값 타입으로. 묶음: 대화 글 `transcript`·`describe`·`headlineRule` / 실패 처리
     `isOutOfUsage`·`errorHandoffs`·`errorTriage` / 계정 고르기 `soloNext`·`autoOff`·`lastResort`. 지금 Solo·ProjectChat·Debate·Vote가
     `Discussion.` 이름으로 부른다(인스턴스 접근은 0). 그 밖에 `saveState`·`keepCutOff`·`loadStateTurn`·`originNote` 등도 같은 꼴.
   - **B5** 멤버·picks 설정 함수(위 MARK 채팅 폴더·멤버·picks)를 `ChatPicks` 같은 주인으로. `configure(room:)`와 `model`을 쓰고 화면·휴대폰이
     부르므로 public 이름(I5)과 S1을 지키는 전달 방식을 그때 정한다.

### 7.3 라운드 9 순서 (2026-12-29, 라운드 8 검토 뒤)

라운드 8 검토(9f9728b6을 읽음)에서 나온 것. 동작은 바꾸지 않고(9-3의 카드 쓰는 시점만 finish 앞으로) 라운드 8의 의도를 채운다.
크기 상한·줄 수 목표 없음(사용자 결정 2026-12-29). 가드 변경 없음. 위 "나중 후보" B4·B5와 7.1은 이번 순서 밖.

1. **9-1 작은 정리** (검토 A1·A3·B3·B4)
   - A1: `scheduler`·`splits`·`goals`의 `precondition(host == nil)`, `debateCancellation`의 `host == nil ?`, `hasWorkSlot`의 `host == nil`은
     host가 weak라 host가 사라진 worker에서 참이 된다. 모두 `isWorker` 기준으로(`finish`가 이미 그렇게 함).
   - A3: `SplitSchedulerHost.conversations`가 `{ get set }`이라 하위방을 `host.conversations.append` + `ChatStore.save`로 넣는다. 목록 주인은
     `ConversationStore`(6.5)이므로 Store에 추가 함수 하나(`add`)를 두고 protocol은 `addChat`(또는 같은 일) + `conversations { get }`. 같은 꼴의
     다른 곳(Discussion.swift 새 채팅 3곳, MeetingRunner, ProjectCreate, DeviceSync, RemoteChats, AgentRooms)은 이번 범위 밖(후보).
   - B3: `ProjectSoloRun.run(…, cancellation:, host:)`의 `cancellation`은 `turn.cancellation`과 같은 값. 인자를 지우고 run 안에서 `turn.cancellation`.
   - B4: `Discussion.ReviewFindings`·`Discussion.ReviewRequest`(Peer.swift `extension Discussion` 안)를 최상위 타입으로. SoloHost 시그니처에서
     `Discussion.`이 빠진다.
   **끝(9-1)**. worker 판정은 `isWorker`로 통일하고 `running`은 host 생존 여부를 그대로 확인한다. 하위방은
   `addChat` → `ConversationStore.add`로 목록 끝에 붙이고 저장한다. `ProjectSoloRun`은 `turn.cancellation`을 직접 확인하며
   `SoloHost`는 Peer.swift 최상위의 `ReviewFindings`·`ReviewRequest`를 쓴다.
2. **9-2 peer는 SoloRun이 연다, SoloRun은 ChatRun이 아니다** (검토 B1·B2 앞부분)
   - `beginPeer` → `SoloRun.run(…, solo:)` → `endPeer` 묶음이 startTurn의 `withPeer`(.opinion·.sorted 두 곳·.solo)와 `answerBusy`에 있다.
     `finish`가 이미 `turn.shared.peerSession`을 닫으므로 뒤의 `endPeer`는 할 일이 없다. SoloRun이 시작할 때 peer를 열고(SoloHost에 `beginPeer`),
     `finish`가 닫는다. `withPeer`와 answerBusy의 짝은 없어진다.
   - SoloRun의 `ChatRun` 채택과 `host as? SoloHost` 실패 가지를 지운다(부르는 곳 없음). ChatRun.swift 설명 갱신.
3. **9-3 `BusyPlanRun`** (검토 A2·B2 뒷부분)
   - `answerBusy`(Route.swift `extension Discussion`)를 SoloHost를 받는 값 `BusyPlanRun`으로. 지금은 SoloRun이 finish한 뒤 busy 카드·TODO 문구를
     써서, 화면·queue가 끝을 먼저 보고 카드가 뒤에 붙는다. 카드를 쓰고 나서 finish한다. 테스트 먼저: project_work.swift busy 케이스에
     "채팅이 끝날 때(runningRooms에서 빠질 때) 이미 카드가 있다"는 확인.
   **끝(9-3)**. `BusyPlanRun`(Route.swift)이 계획 답을 SoloRun으로 받고, 카드·"TODO n개 반영"은 `TurnShared.beforeEnd`에 둔다.
   `finish`가 `end()` 통과 뒤, 자기 turn 변경과 `runFinished` 예약 앞에서 한 번 부른다(멈춤·에러면 쓰지 않음). 카드만 쓰는 가지는 그대로.
   testPeerReview가 `$runningRooms`에서 빠지는 순간의 turn을 읽는다(옛 코드에서 매번 실패).
4. **9-4 `.sorted` 가지의 결정을 순수 함수로** (검토 B5)
   - startTurn `.sorted`에서 판정 뒤의 결정(회의로 열기, `.meeting`→`.one`, 의견 AI 수, 누가 답할지, 답할 AI 없음, route note)을 값만 받는
     static 함수로 빼고 테스트한다. lock·판정 호출·peer·run 시작은 바깥에 둔다.
   **끝(9-4)**. lock이 route가 work로 정해진 뒤라 두 단계다: `Discussion.meetingOrRoute`(판정 회의면 `.meeting`, 아니면 `.meeting`→`.one`) →
   work면 lock·busy(`BusyPlanRun`, lead는 `sortedLead`) → `sortedPlan`(`.noViewers`·`.noAnswerer`·`.answer(route:answering:mentions:)`).
   route note·changeTurn·SoloRun 시작은 가지에 남는다. 테스트 testSortedPlan(표 형식).
5. **9-5 조정자 소유 방식 하나로, Goal은 `hasWorkSlot`** (검토 B6), 라운드 9 끝
   - RunScheduler `unowned`, Split·Goal `weak` → 셋 다 `weak`: 조정자를 강하게 잡는 closure가 있어(RunScheduler:134 main.async,
     SplitScheduler:189 `apply`·:235 `discardSplitLater`의 global.async) 조정자가 host보다 오래 살 수 있고, 그때 `unowned`는 앱을 멈춘다.
     RunScheduler는 `guard let host`(값을 돌려주는 함수는 optional·빈 값). `GoalSchedulerHost.splits`를 지우고 Goal의 빈자리 확인은 `hasWorkSlot`.
   끝: `rg "host == nil" app/modules/AIChat/Discussion.swift`에 조정자·`hasWorkSlot`·`debateCancellation` 줄 없음, `rg "as\? SoloHost|: ChatRun" app/modules/AIChat/Solo.swift` 0,
   `rg "func answerBusy|func withPeer" app/modules/AIChat` 0, `rg "Discussion\.Review(Findings|Request)" app/modules/AIChat` 0,
   세 조정자의 host 소유 방식이 같다, `GoalSchedulerHost`에 `splits` 없음, 전체 테스트 통과.
   **끝(9-5)**. 셋 다 `private weak var host`(선언 옆에 이유 한 줄). RunScheduler는 함수마다 `guard let host`: `registerWorker`는 false,
   `flushQueue`는 nil, `makeWorker`는 host만 부르므로 `preconditionFailure`(호출부 그대로). `steerRead`는 host를 잡고 main.async로 보내던 그대로.
   `GoalSchedulerHost`는 `splits`·`importingMaterials` 대신 `hasWorkSlot`(Goal은 host에만 있어 `!isWorker`는 늘 참, 같은 식).
   SplitScheduler `drainSubs`의 `Discussion.maxRunning` 비교는 그대로(하위방끼리는 subWaiting을 세지 않음).

   **라운드 9 끝(2026-12-29)** — 위 끝 조건을 하나씩:
   - **참** `rg "host == nil" app/modules/AIChat/Discussion.swift` 0줄(9-1: 조정자 `precondition`·`hasWorkSlot`·`debateCancellation`은 `isWorker`).
   - **참** `rg "as\? SoloHost|: ChatRun" app/modules/AIChat/Solo.swift` 0줄(9-2).
   - **참** `rg "func answerBusy|func withPeer" app/modules/AIChat` 0줄(9-2 peer는 SoloRun, 9-3 `BusyPlanRun`).
   - **참** `rg "Discussion\.Review(Findings|Request)" app/modules/AIChat` 0줄(9-1 B4, Peer.swift 최상위 타입).
   - **참** 세 조정자의 host 소유 방식이 같다: `rg "unowned" app/modules/AIChat/*Scheduler.swift` 0, 셋 다 `private weak var host`(9-5).
   - **참** `GoalSchedulerHost`에 `splits` 없음, Goal의 빈자리는 `host.hasWorkSlot`(9-5).
   - **참** 전체 테스트 통과(`zsh tools/tests/run_mode2.sh`, 9-5 커밋).
   - **부분** A3: 하위방은 `addChat` → `ConversationStore.add`이고 `SplitSchedulerHost.conversations`는 `{ get }`이지만, 같은 꼴의 다른 곳
     (Discussion.swift 새 채팅 3곳과 다섯 파일: MeetingRunner, ProjectCreate, DeviceSync, RemoteChats, AgentRooms)은 범위 밖이라 그대로.
   - **부분** 실기: 9-1~9-5 모두 설치한 앱에서 확인하지 않았다(각 커밋 메시지의 확인 항목).
   남은 후보(이번 순서 밖, 그대로 후보): 7.2 나중 후보 B4·B5, 위 A3 범위 밖 곳들, 7.1.

### 7.4 라운드 11~16: 최종 목표까지 (2026-12-29, 라운드 9 검토 뒤, HEAD 480b4d38)

목표 그림: Discussion은 public 이름·`@Published`·큐·send와 주인에게 넘기는 줄만 갖는다. 목록은 `ConversationStore`, 화면은
`ChatNavigation`, 조정은 세 scheduler, 실행은 값, 멤버·picks는 `ChatPicks`, 리뷰 실행은 `PeerReview`, 위임 화면 값은 `SplitBoard`,
계산 static은 값 타입. 라운드 10은 "AIChatCore 분리(보류)"에 쓴 번호라(aichat-split-measure 275) 11부터.
모든 TODO 공통: 동작은 그대로(기존 테스트 기대값 그대로, 바뀌는 곳은 TODO에 적은 것만), 크기 상한·줄 수 목표 없음, 새 public 이름 없음,
가드 변경 없음. **E2 `own` 줄**: `module_extensions.txt`는 hash 대상이고, 파일의 `extension Discussion`이 0이 되면 G4 검사가 그 줄을 지우라고
실패한다. 그래서 옮긴 뒤에도 SoloHost 등 protocol을 따르는 전달 줄은 그 파일의 `extension Discussion`에 남겨 줄이 그대로 맞게 한다.
줄을 지워야만 하는 경우는 사용자 승인(가드 변경) 뒤에만 한다. 0.2의 "worker를 값으로"는 범위 밖(16 뒤 사용자가 정함).

**끝났을 때 참이어야 하는 것(기계로 확인)**
| # | 문장 | 확인 |
|---|---|---|
| G1 | Discussion의 host/worker 판정이 한 가지 | `rg "host [!=]= nil" app/modules/AIChat`에 Discussion 판정 없음(남아도 되는 것: Delegate.swift `DelegateLink.shared.host`, SpaceView URL, KnowledgeMerge·KnowledgeSync의 `remote.host`, ProjectChat:572 `DelegateLink.shared.host`) |
| G2 | 채팅을 목록에 넣는 곳은 Store 한 곳 | `rg "conversations\.(insert\|append)\(" app/modules/AIChat`이 `ConversationStore.swift`뿐 |
| G3 | run 파일이 옮긴 계산 static을 `Discussion.` 이름으로 부르지 않음 | 13·14에서 옮긴 이름으로 `rg "Discussion\.(transcript\|keepCutOff\|recoverInterrupted\|describe\|isOutOfUsage\|errorTriage\|errorHandoffs\|saveState\|loadStateTurn\|recentCount\|originNote\|busyChoice\|busyAsk\|oneLine\|soloNext\|autoOff\|lastResort)\b" app/modules/AIChat tools/tests` = 0 |
| G4 | 멤버·picks와 리뷰 실행에 각자 주인 | Discussion.swift MARK picks 부분과 Peer.swift `extension Discussion`에 몸통 없이 넘기는 줄만 |
| G5 | 남은 `extension Discussion` 파일마다 남는 이유가 문서에 | 7.1 표 갱신(16-2) |
| G6 | 동작이 그대로 | 매 TODO 전체 테스트(`zsh tools/tests/run_mode2.sh`) 통과 |

1. **11 마무리 정리** (라운드 9 검토 A1~A3, TODO 1)
   - `Discussion.running` getter `host != nil ||` → `isWorker ||`(host가 사라진 worker도 자기 채팅을 돈다고 봄).
   - `var isHost: Bool { !isWorker }`(internal)를 두고 host 판정 13곳을 `isHost`로: ProjectChat:417, Route:627, SubRoomViews:50·85,
     ChatTools:193·226, RemoteChats:522·643·757·808·817(`d.host == nil` → `d.isHost`), InboxWatch:44.
   - `TurnShared.beforeEnd`: 안 쓰는 getter를 지우고 `setBeforeEnd(_:)` 하나. 이미 들어 있으면 `precondition`(한 답에 한 단계). `takeBeforeEnd`는 그대로.
   - 끝: G1.

   **끝(11)**. 다시 세니 Discussion의 host 판정은 외부 12곳과 `running` getter를 합쳐 13곳이었다. 외부는 `isHost`, getter는 `isWorker`를 써서
   weak host가 사라져도 worker의 역할이 유지된다. `BusyPlanRun`은 `setBeforeEnd`로 마지막 단계를 등록하고, 이미 단계가 있으면 `precondition`으로
   덮어쓰기를 막는다. `testStartTurn`에서 host를 잃은 worker의 역할과 `finish`를 두 번 불러도 마지막 단계가 한 번만 실행되는지 확인한다.

2. **12 채팅 추가는 Store 한 곳** (라운드 9 A3 범위 밖, TODO 2)
   - `add`의 `atTop` 기본값은 false(끝에 붙임): 지금 `insert(at: 0)`인 곳은 모두 `atTop: true`, `append`인 곳(MeetingRunner:189,
     AgentRooms:43)만 기본값. 목록 순서는 사이드바 순서라 각 TODO가 순서를 확인.
   - 12-1 지금 저장하는 4곳 → `store.add`: ProjectCreate:24(`atTop: true`), MeetingRunner:189(숨은 회의 방, 기본값), AgentRooms:43(기본값),
     DeviceSync:597(`atTop: true`, 앞의 `ChatStore.save`를 지워 두 번 저장하지 않음). 각 곳의 뒤 동작(currentID·알림)은 그대로.

     **끝(12-1)**. 네 곳 모두 넣자마자 저장하고 있었고 모두 host에서 불린다(AgentRooms는 `host ?? self`, `openMeeting`은 host 또는
     `host.openMeeting`, 프로젝트 만들기·이어가기는 화면에서). DeviceSync는 `dropBlanks` 뒤에 `add`가 저장한다. `dropBlanks`는 목록에 있는
     빈 채팅만 지우는데, 새 채팅은 아직 목록에 없어서 저장 순서가 바뀌어도 결과는 같다. 남은 직접 추가는 12-2의 5곳뿐이다.
   - 12-2 빈 새 채팅 5곳(Discussion:807·984·1200, MeetingRunner:205, RemoteChats:772)은 일부러 저장하지 않는다(빈 채팅은 `dropBlanks`가
     버림). `ConversationStore.add(_:atTop:save:)`(기본 true)에 `save: false`. Discussion 세 곳의 같은 꼴(fresh → insert → currentID →
     restoreDraft)은 함수 하나로. 테스트 먼저: 새 채팅을 만들기만 하면 chats 폴더에 파일이 생기지 않는다.

     **끝(12-2)**. 다섯 곳 모두 `store.add(fresh, atTop: true, save: false)`. Discussion 세 곳은 꼴이 달랐다: `newConversation`만 앞 채팅의
     box를 `stashDraft`하고 새 채팅에서 `restoreDraft`한다. 열린 채팅을 지우는 두 곳(`removeChats`, `remove`)은 지운 채팅의 box를 비우고 새
     채팅을 연다. 두 곳은 같아서 `openBlankForDeleted()`로 모았고 `newConversation`은 그대로 뒀다. `ChatStore.save`는 원래 아무것도 없는 채팅을
     쓰지 않는다. 그래서 `save: false`는 이 다섯 곳의 동작을 바꾸지 않고 뜻만 드러낸다. 빠지는 것은 넣을 때의 저장뿐이다. 그 뒤의 저장하는
     변경(첫 메시지, 휴대폰 새 채팅의 계정·모델 설정 등)은 전처럼 저장한다.
     테스트 `testBlankNewChatsNotSaved`(다섯 경로 + store의 `save: false`·worker forward).
   - 끝: G2.
3. **13 계산 static을 값 타입으로** (7.2 후보 B4, TODO 3). 정의는 새 타입으로 옮기고 Discussion에 같은 이름 전달은 남기지 않는다(public 아님,
   호출부를 모두 고침, tools/tests 포함).
   - 13-1 대화 글: `transcript`, `keepCutOff`, `recoverInterrupted`, Route `oneLine` → `enum ChatText`.

     **끝(13-1)**. 네 함수를 `app/modules/AIChat/ChatText.swift`(internal `enum ChatText`)로 몸통 그대로 옮겼다. `keepCutOff`·`recoverInterrupted`가
     부르는 `tryAgainNote`는 Discussion의 다른 실패 문구 곁에 남아 `Discussion.tryAgainNote`로 부른다. `headlineRule`도 그대로 둔다.
     호출부는 Route의 `busyChoice` 안 맨 이름 `oneLine(…)`과 `.map(Self.recoverInterrupted)`를 포함한 앱 18곳, 테스트 5곳이다. 모듈 폴더는
     통째로 컴파일되므로 run_mode2.sh 파일 목록은 바꾸지 않는다.
   - 13-2 실패 분류: `describe(ModelFailure)`, `isOutOfUsage`, `errorTriage`, `errorHandoffs` → `enum ModelFailures`(이름은 TODO가 기존 이름과
     겹치지 않게 고름). Solo.swift:139 `describe(AIUsage?)`는 같은 이름 다른 뜻이라 `usageLine` 등으로 이름을 바꾼다.

     **끝(13-2)**. 네 이름을 `app/modules/AIChat/ModelFailures.swift`(internal `enum ModelFailures`, `FailureText`·`ModelFailures` 둘 다
     기존 이름 없음)로 주석과 몸통 그대로 옮겼다. ModelFailure는 AIRuntime 타입이라 extension으로 넣지 않았다. 호출부는 `Discussion.` 앱
     25곳(Solo·ProjectChat·Debate·Vote·Collaboration)과 `Self.` 5곳(Peer 3, SpaceView 2), 테스트 5곳이다. AutoPick의 `describe(AIUsage?)`는
     `usageLine`으로 바꿨다(ChatComposer 2, Solo 2, RemoteChats 1). Discussion에 전달 함수는 없다.
   - 13-3 상태 턴과 busy 문구: DeviceSync `saveState`·`loadStateTurn`·`recentCount`·`originNote` → `enum ChatStateTurn`, Route
     `busyChoice`·`busyAsk` → `BusyPlanRun` static(쓰는 곳이 BusyPlanRun과 Route의 busy 카드 함수).

     **끝(13-3, 라운드 13 끝)**. 네 함수와 그들이 쓰는 `stateTurnFile`을 DeviceSync.swift 안 internal `enum ChatStateTurn`(기존 이름 없음)으로
     주석과 몸통 그대로 옮겼다. 파일 이름·위치(`state-turn`)는 그대로다. 호출부는 앱 12곳(Solo 6, ProjectChat 4, DeviceSync 2)과 테스트 4곳이다.
     `busyChoice`·`busyAsk`는 `BusyPlanRun` static이 됐고 쓰는 곳은 BusyPlanRun 안 4곳(`Self.`)뿐이었다(busy 카드 버튼 함수는 부르지 않음).
     테스트 3곳은 `BusyPlanRun.busyAsk`. DeviceSync·Route의 `extension Discussion`에는 다른 함수가 남아 E2 `own` 줄과 가드는 그대로다.
     전달 함수는 없다. 13 끝 조건 rg 0.
   - 계정 고르기 static(`soloNext`·`autoOff`·`lastResort`)은 14에서(두 번 옮기지 않게). `maxRunning`은 설정 상수라 그대로.
4. **14 ChatPicks** (7.2 후보 B5, TODO 2). Discussion.swift 1831-2046에 public 이름 0(I5에 걸리지 않음).
   - 14-1 계산: `soloNext`, `autoOff`, `lastResort`, `memberIDs`, `standingMembers`, `crew`, `chatPicks`, `mentionCandidates`, `picturePick`,
     `pickAccountAuto`의 고르기 부분 → model·채팅 목록을 받는 값 `struct ChatPicks`. Discussion은 `picks`(계산 속성)로 만들어 넘기고,
     RunHost/SoloHost 요구사항은 Discussion이 전달.

     **끝(14-1)**. `app/modules/AIChat/ChatPicks.swift`(internal `struct ChatPicks`, 기존 이름 없음)로 `soloNext`(static·`room:`·현재 채팅),
     `memberIDs`, `autoOff`(static·인스턴스), `standingMembers`, `crew`, `chatPicks`, `picturePick`, `lastResort`(static·인스턴스),
     `mentionCandidates`를 주석과 몸통 그대로 옮겼다. 읽는 값을 세어 init은 `model`, `chat: (UUID) -> Conversation`, `currentID`,
     `mentionQuery`, `label` 다섯이다. Enterprise lock은 전처럼 채팅의 `enterpriseLock`에서 읽어서 따로 받지 않는다. `currentID`·`mentionQuery`는
     클로저라 짧은 꼴과 @ 목록이 부를 때만 읽는다(worker 스레드의 `chatPicks`·`soloNext(room:)`가 창 상태를 더 읽지 않게).
     Discussion은 `var picks`(부를 때마다 새로 만듦)와 SoloHost 요구사항 `chatPicks` 전달 한 줄만 둔다. 짧은 꼴(`memberIDs`, `crew(project:)`,
     `soloNext`, `standingMembers()`)은 ChatPicks 안에 있어서 Discussion에 전달 함수가 없다. `pickAccountAuto`에는 고르는 계산이 없고 쓰기만 있어서
     14-2로 둔다. 호출부는 앱 `Discussion.` 8곳(Solo 4 중 주석 1, ProjectChat 3, LocalIlluminati 주석 1)이 `ChatPicks.`로, 맨 이름과 `discussion.`
     33곳(Discussion 16, ChatComposer 6, TodoChatsApp 4, Peer 3, RemoteChats 2, Route·SpaceView 각 1)이 `picks.`로 바뀌었고, 테스트 25줄의 28곳이 `picks.`로
     바뀌었다(ChatWindow·ChatRecords 주석의 `Discussion.picturePick`·`memberIDs`도 `ChatPicks.`로). 13 끝 조건과 같은 rg(`Discussion\.(soloNext|autoOff|lastResort)\b`)는 0이다.
   - 14-2 바꾸기: `toggleMember`, `pickAccount`, `pickModel`, `pickEffort`, `settleMembers`, `pickAccountAuto`의 쓰기 → ChatPicks가 바뀐 설정을
     계산하고 Discussion은 `configure(room:)`로 쓰기만. `soloBinding`·`openChatFolder`·`linkedProject`·`promptInput`은 폴더·프롬프트라 그대로.
   - 끝: MARK picks 부분은 넘기는 줄만(G4 앞 절반).

     **끝(14-2, 라운드 14 끝)**. 여섯 선택 함수의 설정 변경 계산을 `ChatPicks`로 옮겼다. 예전 리뷰 채팅만 `settleMembers`가
     적용할 변경을 돌려준다. `Discussion`은 기존 순서대로 `configure(room:)`로 저장한다. MARK picks에는 `picks` 생성과 전달,
     기존 폴더·프롬프트 함수 네 개가 남는다. 화면·휴대폰의 호출 이름과 `currentID` 짧은 꼴은 그대로다.
5. **15 PeerReview** (라운드 9 검토 B3, TODO 2, 가장 위험)
   - 변경 스냅샷(`ProjectSnapshot`: `documents`·`editedFolders`·`take`·`changes`·`documentChanges`)은 이미 Peer.swift 786~의 따로 된 값이라 할 일 없음
     (계획 때 잘못 셈, 7.4 쓴 뒤 확인).
   - 15-1 ask_ai 세션: `peerAccount`, `peerAnswer`, `peerInstruction`, `beginPeer`, `notePeerOutcome`, `endPeer` → `final class PeerReview`(host weak,
     좁은 `PeerHost` protocol: 먼저 이 함수들이 읽는 Discussion 이름을 센다). Discussion은 `peers: PeerReview`(lazy, host 전용 여부는 지금 호출처럼).

     **끝(15-1)**. `Peer.swift`의 `PeerReview`가 세션을 맡고, 각 Discussion은 worker까지 자기 `peers`에 호출을 넘긴다.
     `SoloRun`이 열고 `finish`가 닫는다. `beginPeer`는 worker의 `conversations`에서 turn을 찾고 멤버는 `ChatPicks`에서 받는다.
     `PeerHost`가 제공하는 Discussion 인스턴스 이름은 10개다(콜백 포함). `peerView`·`firstLine`은 Discussion의 정적 함수다.

     | 함수 | Discussion에서 읽거나 호출 | Discussion에 쓰기 |
     | --- | --- | --- |
     | `peerAccount` | `model.accounts`, `model.latestUsage`, `lock(of:)`, `currentID` | 없음 |
     | `peerAnswer` | `permits(_:room:)` | 없음 |
     | `peerInstruction` | `model.accounts`, `model.latestUsage`, `picks.autoOff`, `lock(of:)`, `label` | 없음 |
     | `beginPeer` | `model.collaboration`, `model.accounts`, `model.latestUsage`, `conversations`, `picks.memberIDs(room:)`, `picks.autoOff`, `lock(of:)`, `label`, `heldTeam`, `holdMeeting`. 콜백에서 `peerAccount`로 리뷰어를 고르고 `peerAnswer`를 통해 `permits(_:room:)` 확인 | `changeTurn`으로 `peerFolded`, `activity`, `peerNotes` 변경 |
     | `notePeerOutcome` | 없음 | 없음 |
     | `endPeer` | `model.accounts` | 없음 |

     host와 worker 모두 병렬 호출 전에 생성자에서 `peers`를 초기화한다. `turn.shared.peerSession`은 TurnContext에 있다.
     `beginPeer`가 설정하고 `notePeerOutcome`·`peerInstruction`이 읽고 `endPeer`가 비운다.

   - 15-2 리뷰 카드: `reviewChanges`, `requestedReview`, `markReview` → PeerReview. SoloHost 구현은 Peer.swift `extension Discussion`에서
     PeerReview로 넘기기만(E2 줄 유지). `testPeerReview`가 경로를 지키고, 부족한 경우가 있으면 테스트 먼저.
   - 끝: Peer.swift `extension Discussion`에 몸통 없이 넘기는 줄만(G4 뒤 절반).

     **끝(15-2, 라운드 15 끝)**. `PeerReview`가 멤버 리뷰와 요청한 리뷰를 실행하고 카드에 결과와 반영 수를 쓴다.
     세 함수가 직접 쓰는 Discussion 인스턴스 이름은 `label`, `model`, `changeTurn` 셋이다. 모두 기존 `PeerHost`에 있어 10개 그대로다.
     `requestedReview`의 비동기 작업은 늦게 온 결과도 카드에 쓰도록 끝날 때까지 worker를 잡아 둔다.

     `Peer.swift`의 `extension Discussion`은 세 `SoloHost` 호출을 `peers`로 넘긴다(E2 `own` 유지).
     `peerView`·`sideView`는 `WorkspaceBinding`의 속성을 그대로 돌려준다. 몸통이 남은 함수는 두 개다.
     `savedConversation`은 프로젝트의 목표와 회의 기록을 위해 worker의 사본 대신 메인 스레드에서 host의 최신 채팅을 읽는다.
     `firstLine`은 ask_ai·리뷰·회의 카드가 제목을 같은 규칙으로 뽑을 때 함께 쓴다.

6. **16 남은 extension 판정과 마감** (TODO 2)
   - 16-1 SplitBoard: `splitRecords`·`splitPlans`(`@Published`)와 `splitWatch`를 화면용 `final class SplitBoard: ObservableObject`로. Discussion은
     `splitBoard`를 갖고 같은 이름의 전달 속성을 둔다. 전달 속성만으로는 Discussion 관찰자에게 바뀜이 안 가므로
     `splitBoard.objectWillChange`를 Discussion의 `objectWillChange`로 넘긴다(`store`·`navigation`과 같은 방식). 위임 상태가 바뀔 때 사이드바·하위방 카드가
     실제로 다시 그려지는지 테스트나 미리보기로 확인. SubRoomViews 읽기 함수는 SplitBoard로, `allowForSplit`
     등 Discussion이 필요한 줄은 남겨 E2 줄 유지. `GoalSchedulerHost.splitPlans`는 그대로 이름 유지. 사이드바 회귀: `zsh tools/tests/sidebar_redraws.sh`의
     숫자가 S4 기록(스트리밍 2–3, 타이핑 0, hover 0)과 같은지.
   - 16-2 job wake와 마감: ChatTools `jobWakeWaiting`과 깨우기를 주인 하나(예: `JobWakes`, host 전용)로. 남은 `extension Discussion`
     파일을 "화면 동작이라 남김 / 옮김"으로 판정해 7.1 표 갱신. 0.1의 I2·I4와 G1~G6을 하나씩 다시 판정해 이 절 끝에 "라운드 16 끝"으로 적는다.

**라운드 16 구조 정리 (2026-12-30)**

- I2·G5를 확인했다. 7.1 표의 16개 파일만 남았다. G1~G3의 역할 판정, 목록 추가 위치, 이전 계산 함수 호출도 다시 확인했다.
- I4·G4의 역할 분리는 진행됐다. `ChatPicks`와 `PeerReview`가 선택과 검수를 맡는다. 다만 `Discussion`은 여전히 턴 시작, 화면에 보이는 실행 상태, 저장 대화 조회와 공용 제목 처리도 한다. worker도 여전히 Discussion이다.
- `RunScheduler`가 방마다 worker와 중단 뒤 전송 여부를 한 기록으로 관리한다. 중단 토큰과 추가 입력은 그 worker의 턴에서 읽는다. 이전 worker의 지연된 중단·완료 통지는 새 답변에 적용하지 않는다.
- 일반 작업은 하위방 예약을 제외하고, 하위방은 전체 한도까지 사용한다. `JobWakes`도 시작 시점과 같은 기준으로 대기 여부를 정한다.
- 전체 검사에서 가상 Mac을 쓰는 MLX 검사는 6단계에서 10단계로 옮겼다. 8~9단계와 병행하고 선택 검사에서도 실행한다. 이전 기록과 비교할 때는 6단계 시간만 보지 말고 전체 시간을 비교한다.
- G6 확인 결과: 변경을 합친 최종 코드로 전체 검사 통과(328.6초, 앱 검사 170개, 실제 accounts.json 변경 없음). 각 변경마다 전체 검사를 따로 완료한 것은 아니다. 사이드바 별도 측정은 20개·700개 대화 각 3회 모두 스트리밍 200회에 목록 2회, 입력과 hover에 0회였다. 설치 앱 수동 확인은 하지 않았다.

**순서 이유**: 11은 weak host 구멍이라 먼저. 12는 6.5 "목록 주인은 Store"의 끝이고 16의 DeviceSync·SplitBoard와 닿음. 13은 picks·Peer 코드가
부르는 static이라 14·15 앞(옮길 코드가 이미 값 타입을 부름). 14가 15 앞: `beginPeer`가 `memberIDs(room:)`를, `peerAccount`가 picks를 읽어서
ChatPicks가 먼저 있으면 PeerHost가 좁아진다.
**사용자 결정으로 남긴 것**: E2 `own` 줄 줄이기(파일이 0이 될 때만, 가드 변경), worker를 값으로(16 뒤), 실기 확인(7-1·7-5·8-2·8-7·9-1~9-5).

---

### 7.5 저장과 기기 간 동기화 (2026-12-30)

| 동작 | 담당 | 지킬 규칙 |
|---|---|---|
| 로컬 저장·읽기 | `ChatStore` | 파일 교체에 성공한 뒤에만 `links.saved`를 호출한다. 일반 읽기에는 모델 별칭을 적용하고 마이그레이션은 원래 ID를 읽는다. |
| 채팅 사본 만들기·이어가기 | `SyncSnapshot.portable`·`localChat` | 양쪽에서 이미지 참조·작업 경로·미완성 출력을 제거한다. 본문과 Enterprise 잠금은 유지한다. 본문 안에 사용자가 쓴 경로까지 지우지는 않는다. |
| 채팅 창 | `Discussion.openRemote`·`continueFromDevice` | 선택한 사본의 읽기 결과만 표시한다. 이어가면 새 로컬 ID와 세션을 쓴다. |
| 지연 저장·전체 대조 | `DeviceSync.flushPending`·`enqueue` | 공유 해제·폴더 변경·사본 삭제 시 대기 묶음을 비운다. 이미 파일 작업 큐에 들어간 쓰기는 순서대로 마친다. |
| 기기 폴더 정리 | `DeviceSync.cleanCopies` | 자동 정리는 앱의 UUID 파일명만 대상으로 삼고 로컬에 아직 존재하는 미판독 대화는 보존한다. 사용자가 사본 삭제를 선택하면 기기 정보와 iCloud 대기 항목도 정리한다. 폴더는 비어 있을 때만 지운다. |
| 지식 검토 연결 | `DeviceSync.connectKnowledge` | 검토할 대화 ID를 제공하는 함수만 `KnowledgeSync.start`에 전달한다. |

검증 위치는 `tools/tests/chat_links.swift`와 `tools/tests/device_sync.swift`다. 임시 홈에 가상 기기 폴더를 만들며 실제 iCloud 전송, 여러 Mac 사이의 네트워크 지연은 재현하지 않는다.

### 7.6 유지보수 작업 계획

현재 동작과 저장 형식은 유지한다. Coordinator 도입과 Goal·TODO·회의·검수의 자동 실행 정책 변경은 이 계획에서 제외한다.

| 순서 | 변경 범위 | 완료 기준 |
|---|---|---|
| 3-1 | `ChatPicks.swift`의 `TurnPlan.select`가 참여자와 실행 방식을 결정한다. 기존 `Discussion.runChoice`를 재사용한다. | 일반 질문, 직접 지목, 회의, 프로젝트, TODO에서 같은 입력에 같은 참여자와 실행 방식이 선택된다. 거절된 요청은 실행 자리를 차지하지 않는다. |
| 3-2 | `Discussion.finish`는 답변 저장, `RunScheduler.runFinished`는 실행 종료와 후속 작업을 맡도록 호출 순서를 정리한다. | 성공·실패·중단·지금 보내기 각각에서 종료 처리는 한 번만 일어난다. 이전 작업의 늦은 응답은 새 작업과 대기열에 영향을 주지 않는다. |
| 3-3 | 일반 채팅부터 작업용 `Discussion` 복사본이 실제로 쓰는 값과 화면 상태를 구분한다. `TurnContext`와 기존 실행 타입으로 대체 가능한 의존성부터 줄인다. | 두 방에서 동시 실행하며 방을 전환해도 초안·첨부·답변·중단이 원래 방에 남는다. 사이드바 다시 그리기 횟수도 비교한다. |
| 4 | 로컬 저장 실패를 사용자에게 알리는 방법과 재시도 범위를 정한다. 두 Mac에서 공유 해제, 폴더 변경, 사본 삭제, 오프라인 복귀를 점검한다. | 임시 대화만 사용해 실패 후 원본 보존과 재시도를 검증하고, 실제 기기 결과와 자동 검사 결과를 구분해 기록한다. |
| 5 | 작은 작업의 검수 호출과 검사 시간을 측정한다. | 검수 경로별 호출 수와 전체 검사 시간을 구분하고 정책 변경 전 기준을 기록한다. |

**3-1 역할 구분**

- `Discussion.startTurn`이 실행 가능 여부와 이미지 전용 요청을 먼저 확인하고, 이전 형식의 멤버 설정을 정리한다.
- `TurnPlan.select`는 대상 방의 설정과 사용량, 지목된 AI, 진행 중인 TODO를 읽어 실행 계획 또는 거절 사유를 돌려준다. 이 단계에서 대화를 저장하거나 작업을 등록하지 않는다.
- 계획이 승인되면 `startTurn`이 선택된 대표를 기억하고 턴을 저장한 뒤 작업을 시작한다. AI 판정이 필요한 요청은 판정 후 `plan.participants(for:)`가 참여자를 정한다. 프로젝트 쓰기 잠금은 계속 실행 쪽에서 처리한다.
- 검사 위치는 `tools/tests/project_work.swift`의 `testRunChoice`, `testSortedPlan`, `testStartTurn`이다.

단계마다 독립적으로 되돌릴 수 있게 변경을 나눈다. 기존 검사와 권한 규칙을 유지한다. 자동화 시간은 별도로 작은 작업의 AI 호출 수, 테스트 시간, 검수 대기 시간을 나누어 측정한 뒤 정책 변경 여부를 판단한다.

**3-2 종료와 후속 실행**

`Discussion.finish`가 한 번만 종료를 받아 검수 도구를 닫고 최종 변경과 저장을 요청한다.
일반 답변과 직접 이미지 생성은 같은 `runAnswer` 경로를 쓴다. 같은 직렬 큐에서 실행 본문이 반환되고 프로젝트 잠금이 풀린 다음에
메인 스레드로 종료를 전달한다. `RunScheduler.runFinished`가 worker 일치 여부를 확인한 뒤 실행 자리를 반환하고 대기열을 처리한다.
Stop은 대기열을 남기고, 지금 보내기는 대기열을 바로 진행한다. `testStartTurn`은 오류 저장 직후 정리를 일부러 지연시켜 이를 확인한다.

**3-3 화면과 실행**

`Discussion`은 입력을 준비하고 화면에 턴을 추가한다. `ChatRun.swift`의 `AnswerRun`은 준비된 값과 `AnswerHost`로 실행한다.
판정 뒤에 회의방을 여는 경우에만 전달받은 함수를 호출한다. worker는 화면용 저장소 변경을 구독하지 않으며 탐색 상태와 위임 게시판은
처음 접근할 때 생성한다. worker 자체는 여전히 `Discussion`이고, 초안과 읽지 않음 정보는 호스트와 분리된 임시 상태를 쓴다.

사이드바 검사(`zsh tools/tests/sidebar_redraws.sh`)에서 방 20개와 700개 모두 기존과 같은 결과였다.
답변 200회 갱신 중 목록은 2회, 입력 50회와 마우스 이동 20회 중에는 각각 0회 다시 그렸다. 창 크기 변경 속도는 이 검사로 측정하지 않는다.

**4 저장 실패 처리**

- `ConversationStore`는 원자적 파일 교체에 실패한 대화 ID만 기록한다. 채팅창에서 다시 저장을 누르면 현재 메모리의 최신 대화를 저장한다.
  이후 일반 저장이 성공해도 경고가 사라진다. 대화가 목록에서 사라지면 재시도 대상에서도 빠진다.
- 저장에 실패한 대화는 종료 알림으로 사본을 발행하지 않는다. 지연 저장과 전체 대조에서도 기존 사본을 유지한다.
- 앱 종료 시 한 번 더 시도한다. 저장 장치에 계속 쓸 수 없으면 종료 후 미저장 내용은 복구할 수 없다. 별도 백업 파일을 추가하지 않았다.
- `testChatLinks`는 쓰기 실패와 원본 보존, 수정 후 재시도, 삭제 후 재생성 방지를 다룬다. `testDeviceSync`는 임시 기기 폴더에서
  공유 해제·사본 삭제·저장 실패·폴더 변경·쓰기 복구 후 재대조를 확인한다. 실제 Mac 두 대의 iCloud 네트워크 단절과 재접속은 별도 실기 항목이다.

**5 작은 작업의 시간과 호출 수**

`zsh tools/tests/run_mode2.sh`의 `WORK_SAMPLE`은 임시 저장소에서 README를 수정하는 모의 AI 실험이다.
`testPeerReview`는 답변 후 검수, `testRequestReview`는 작업 중 검수를 측정한다. 일반 의견 요청은 제외한다.

| 상황 | 작업 AI | 검수 AI | 분류 AI | 관측값 |
|---|---:|---:|---:|---|
| 답변 후 검수, 지적 없음 | 1 | 1 | 1 | 전체 1.73초, 입력 합계 12,784바이트 |
| 답변 후 지적 반영, 작업 AI가 재확인까지 요청 | 2 | 2 | 1 | 전체 2.04초, 입력 합계 23,645바이트 |
| 작업 중 검수 요청 후 같은 답변에서 처리 | 1 | 1 | 미집계 | 검수 대기 0.55초 |

두 번째 사례에서 재확인은 선택 사항이다. 작업 중 `request_review`를 호출하면 답변 후 자동 검수를 생략한다.
입력 합계는 모의 호출의 UTF-8 크기다. 실제 비용이나 서비스 응답 속도, 두 경로의 시간 절감률은 측정하지 않았다.

전체 검사 1회는 291.3초였다. 앱 테스트 170개 실행에 177.9초(61%), 앱 테스트 컴파일에 41.6초,
모듈 검사에 41.3초, Workspace MCP 검사에 25.4초가 들었다. 병렬 실행한 MLX·Space, 화면, 아이콘 검사는
앱 테스트보다 먼저 끝나 추가 대기 시간이 없었다. 실제 계정 파일은 변경되지 않았다.

`tools/affected_tests.sh`는 `ChatWindow.swift` 또는 `ChatRun.swift` 하나만 바뀌어도 현재 `ALL`을 선택한다.
작은 변경은 관련 검사와 검수를 먼저 진행하고 지적 반영 후 최종 상태에서 전체 검사를 수행하는 방식을 권한다.
같은 코드와 환경에서 전체 검사를 중복 실행하는지 먼저 확인하고, 검사 범위 축소는 누락 가능성을 검증한 뒤 결정한다.
이번 단계에서는 자동 실행 정책과 검사 선택 규칙을 유지했다.

## 8. E6 재측정 → `AIKnowledge` GO/NO-GO (판정)

Knowledge 묶음 = KnowledgeApproval 281, KnowledgeCandidates 262, KnowledgeMerge 963, KnowledgeReview 1,189, KnowledgeSync 606,
Memory 1,154, Skills 590, ProjectMemoryCleanup 229, ProjectMemoryLink 206 = 5,480줄(이전과 같음). UsageShare(96)는 KnowledgeSync가 쓰므로
측정 때 "같이 가는 후보"로 따로 센다.

**측정 (E6a)**
- `tools/probes/aichat_split_measure.py`(새 probe, 가드 아님): `three_part_measure.py`의 AST 함수(빌드, `-dump-ast`, `decl=`/`bind=` 읽기,
  `code_only` 단어 일치)를 import해서 AIChat 파일 묶음 두 쪽 사이의 이름을 센다. 출력은 정렬되고 시간이 없다(같은 HEAD = 같은 출력).
  `--bundle knowledge`(위 9개)와 `--with UsageShare` 옵션. **주의**: `three_part_measure.py`는 `KEEP = {"AIRuntime", "AIIntegrations", APP}`(24행)
  밖 모듈의 자기 모듈 안 참조를 버린다(150행 근처). AIChat 안 묶음 사이를 세려면 `KEEP`을 인자로 받게 고치거나(그 probe의 출력이 안 바뀌는지 확인)
  새 probe가 자기 `KEEP`에 `AIChat`을 넣어야 한다. 안 그러면 AIChat 안 참조가 0으로 나온다.
- 묶음 경계: Discussion을 받는 입구(`KnowledgeReviewLink.run(in:)`·`runIfIdle(in:)`, `ProjectMemoryCleanupLink.runIfIdle(in:)`)는 **AIChat에 남는
  쪽**으로 센다. 그 입구가 묶음에 들어오면 K4·K5가 구조상 실패하기 때문이다. 그래서 측정은 "입구를 뺀 묶음 핵심(저장소·검토 로직)"과 "입구 포함" 두 줄을 낸다.
  경계(aa48fe9): ProjectMemoryCleanup.swift는 파일 전체가 `ProjectMemoryCleanupLink`(입구)다. KnowledgeReview.swift의 Discussion 참조는 909~1189행의
  `KnowledgeReviewLink`에 몰려 있고 회의 외에 `conversations`·`listedConversations`·`anyRunning`·`model`·`projectParts`·`memoryLock`·`eyeRoom`·`meets`·
  `autoPicked`·`label`을 쓴다. E6a는 먼저 이 입구 타입을 AIChat 쪽, 나머지 타입(결정 값·후보·병합·저장소·회의 결과 적용 같은 순수 로직)을 핵심으로 나눈 타입 목록을
  문서에 적고 그 목록으로 센다. 입구에서 쓰는 이름은 (b)(AIChat → 핵심)로 센다.
- 센다: (a) 묶음 → AIChat 나머지 internal/public 이름(파일별), (b) AIChat 나머지 + App → 묶음 internal/public 이름(파일별), (c) 묶음 경계를
  넘는 `extension`, (d) 묶음 코드의 단어 `Discussion`, (e) 묶음이 import해야 할 모듈.
- 결과는 `docs/aichat-split-measure.md`에 "재측정 (E6, HEAD …)" 절로, 이전 숫자(46/56, 58/13)와 나란히.

**GO 기준 (모두 참이어야 GO. 방향: 묶음이 AIChat 아래, AIChat이 import)**
| # | 기준 | 이유 |
|---|---|---|
| K1 | (a)의 internal 이름이 0이거나, 남은 이름마다 "묶음으로 같이 옮김"(그 이름도 (a)·(b)를 다시 만족) 또는 "묶음의 protocol/closure로 주입"이 적혀 있고, 주입 요구사항(protocol 함수·속성 하나, closure 하나 = 1)의 합이 12 이하 | 0이 아니면 사이클(AIChat ↔ AIKnowledge). 요구사항이 많으면 Discussion을 다시 감싸는 것(30개짜리 protocol 하나로 통과하지 못하게 개수로 센다) |
| K2 | (b)로 **새로** public이 되는 이름(`docs/api/AIChat.txt`에 이미 있는 이름은 빼고 셈)이 30개 이하이고 각 이름에 이유가 있음 | THREE_PART_PLAN D0·MODEL_HUB_PLAN M7과 같은 기준. AGENTS.md "making internals public in bulk" 금지 |
| K3 | (c) = 0 (묶음 안끼리의 extension, 예: KnowledgeMerge → KnowledgeSync는 괜찮음) | 다른 모듈 타입 extension에 로직 금지 |
| K4 | 핵심(입구 제외, 위 경계)에서 (d) = 0: 핵심은 회의를 `MeetingRunner`(E5b)로만 부탁한다 | 지금의 단어 수(KnowledgeReview 15, ProjectMemoryCleanup 5)는 대부분 입구 안이라 K4의 숫자가 아니다: E6a가 핵심만 다시 센다. Discussion은 AIChat의 중심이라 아래 모듈이 알 수 없다 |
| K5 | (e)가 지금 graph 안의 모듈뿐: AIAccounts, AILocalization, AIRuntime, AIWorkspace, AIProjects, AIChatRecords, AIModels* (AIChat·AISpaces 없음). `Conversation`·`ChatTurn`은 AIChat 타입이므로(1.6) 묶음은 채팅을 값 snapshot(묶음이 정한 작은 struct, AIChat이 채워 넘김)으로 받아야 한다. 그 struct의 필드 수를 같이 적는다 | graph 변경이 새 줄 하나로 끝남. `Conversation`을 AIChatRecords로 내리는 건 별도의 큰 일이라 이 판정에 넣지 않는다 |
| K6 | 묶음 **계약 테스트**가 될 것(저장소·병합·후보·스킬: `testKnowledgeCandidates`, `testKnowledgeSync*` 7개, `testMemory`, `testMemoryRecall`, `testSkillStore`·`testSkillSave`·`testSkillRead`)이 AIChat 없이 묶음 + 아래 모듈로 컴파일될 수 있음. Discussion을 만드는 **앱 경로 테스트**(`testKnowledgeReview`, `testProjectMemoryCleanup`, `testProjectMemory*`)는 AIChat 쪽에 남는 것으로 따로 적는다 | 모듈 계약 테스트를 만들 수 있어야 함 |

- **GO**: 측정 결과와 "옮길 파일·새 public 이름 목록·seam 목록"을 문서에 적고, 모듈 만들기 TODO 초안(새 모듈 `tools/new_module.sh AIKnowledge`,
  graph 줄, contract, boundary, MODULES.md·AGENTS.md 줄, test_map)을 이 문서 11절 표 아래 "E6 뒤"에 적는다. 보드에 올리는 일과 만드는 일은 별도 TODO다.
- **NO-GO**: 어떤 기준이 몇으로 실패했는지와, 그 기준을 바꿀 일(예: K1의 남은 이름 상위 파일, K4의 남은 회의 호출)을 적는다. 모듈은 안 만든다.
  파일 이름은 이미 `Knowledge*`·`Memory*`·`Skills`·`ProjectMemory*`로 모여 있으니 그대로 둔다.
- E5b(MeetingRunner)가 안 끝났으면 E6은 K4에서 NO-GO가 거의 확실하다. 그래서 E6은 E5b 뒤, 가능하면 E5 전체 뒤에 한다(9절).

**위험**: 단어 일치·정규식 방법의 한계(aichat-split-measure "Limits")는 그대로다. 판정이 경계값(K2가 28~32 등)이면 놓친 이름이 있을 수 있으니
App·AIChat 쪽 사용처를 rg로 한 번 더 세고, 둘 중 큰 값으로 판정한다.

**결과 (E6a·E6b, HEAD 2d9f66be)**: **NO-GO**. 핵심 기준 K1 internal 26(UsageShare 포함 14, seam 초안 주입 12~18 → 18), K2 새 public 96,
K3 0(통과), K4 1(`KnowledgeSync.start(discussion:)`), K5 AIChat 필요(snapshot 필드 11), K6 0/13. 숫자·타입 목록·바꿀 일은
`docs/aichat-split-measure.md` "재측정 (E6, HEAD 2d9f66be)"(I7). 모듈은 만들지 않았고 11절 "E6 뒤" 초안도 없다.

---

## 9. 순서와 의존

```
E2
E1a → E1b → E1c1 → E1c2 → E1d → E1e ─────────────────→ E4a1 → E4a2 ─┐
E2 → E3a → E3b → E3c1 → E3c2 → E3d1 → E3d2 → E3e ────────────────────┴→ E4b → E4c1 → E4c2 → E4d
E4d → E5a → E5b → E5c1 → E5c2 → E5d → E5e1 → E5e2 → E5f
E5b (권장 E5f) → E6a → E6b
```
- E1과 E3은 파일이 거의 안 겹쳐 따로 돌 수 있다(E1: ChatWindow.swift와 새 View 파일, E3: Discussion·실행 파일). 겹치면(E1d 입력과 E3d1 Attachments가
  같은 함수를 부를 때) 나중 쪽이 rebase.
- E4a(화면 상태)는 E1 뒤만 기다린다: 호출부가 하위 View 파일들로 흩어진 뒤라야 충돌이 적다. 답 상태(E3)와는 무관하다.
- E4b부터는 Discussion.swift의 저장·실행 부분을 고치므로 E3e(같은 파일의 답 상태 정리)와 E4a2 둘 다 뒤에 한다.
- E5는 E3(`TurnContext`)·E4d(`RunScheduler`) 뒤. E6은 E5b 뒤(K4), 가능하면 E5f 뒤.

---

## 10. 확인 안 한 것 / 가정

- 1.3의 숫자는 단어 일치라 주석이 섞였을 수 있다. E3a 시작 때 코드만(주석·문자열 제외, `check_module_dependencies.code_only`) 다시 센다.
- 하위 View로 바꿀 때 SwiftUI 갱신 범위가 줄어 화면이 더 빨라질 것이라는 건 가정이다. 측정하지 않았고, 목표도 아니다(동작 그대로가 목표).
- K1 주입 요구사항 12는 이 문서가 정한 목표값이다. 이전 측정(53 + 79 이름)을 static·값 메서드로 줄였을 때의 추정이다.
- 하위 View·E4 파일의 줄 수(`~`)는 행 범위로 낸 추정이다.
- 그림 번호 외에 답 중간에 여러 스레드가 함께 바꾸는 `active*`가 있는지는 안 읽었다(E3a에서 확인).
- `ConversationStore`로 `conversations`를 옮기면 S1 snapshot의 `@Published` 표시가 바뀐다고 봤다. 실제 symbolgraph 출력은 E4c에서 확인.
- E6 GO 뒤 모듈 만들기는 AGENTS.md상 사용자 승인 대상(새 모듈·graph)이다. 사용자 결정(2026-12-25)이 이 묶음의 승인 카드를 없앴지만, 그 TODO를 만들 때
  다시 확인한다(11절 E6b가 초안만 쓰는 이유).

---

## 11. TODO 표 (약 30분 단위)

공통 완료 기준(2절): 전체 run_mode2 통과, `check_modules.sh`(slow 포함) 통과, 빌드 또는 그 대체 기록, 기존 테스트 기대값 그대로, commit·push.
아래 "완료 기준"은 그 위에 더하는 것이다.

| # | 제목 | 선행 | 할 일 | 완료 기준 |
|---|---|---|---|---|
| E2 | [E2] extension Discussion 새 파일 금지 가드 | – | `module_extensions.txt`에 `own` 줄 23개, `check_modules.py`에 `own_extension_problems(root)`(목록 밖 실패, 빈 줄 경고)와 `g4_extensions()`의 `own` 줄 분리, 새 `tools/tests/test_own_extensions.py`(run_mode2 module checks 블록에 실행 줄, 가드 hash 목록에 추가), MODULES.md G4·Rules·Exceptions·G4 승격 조건 (3), guard hash | 목록 밖 새 파일의 `extension Discussion`(4가지 모양)이 실패하는 것을 테스트가 확인, 지금 코드는 새 경고 0으로 통과 |
| E1a | [E1a] TurnView·줄 표시 파일로 옮기기 | – | 시작 전 미리보기 `/tmp/e1-before`(render_chat.sh의 모든 옵션). `TurnView`·`VoteResultView`·`ModeChangeMarker` → ChatTurnView.swift, 줄 표시(4096~4691) → ChatTurnLines.swift. `private` 삭제만 | 미리보기 파일 비교 같음(다르면 차이 설명) |
| E1b | [E1b] 입력·패널·그림·원격 View 파일로 | E1a | `ChatInputTextView`·`MultilineInput` → ChatInput.swift, 패널·그림(3526~4035, `SidebarMenuAction` 제외)·`RemoteChatView` → ChatPanels.swift | 미리보기 같음, `testChatNotes`·`testWindowDrag` 통과 |
| E1c1 | [E1c1] 사이드바 전용 struct 옮기기 | E1b | `SidebarRowsHeight`·`CappedSidebarRows`·`SidebarRow`·`ChatChildren`·`ChildRoomRow`·사이드바 PreferenceKey·`SidebarMenuAction` → ChatSidebarRows.swift | 미리보기 같음, `testSidebarPin` 통과 |
| E1c2 | [E1c2] ChatSidebar 하위 View | E1c1 | 사이드바 254~1081 + `sharedFolders`·`popUpAddShared`·`addSharedMenu` → `struct ChatSidebar<Model>`(ChatSidebar.swift). 1.2·3절의 객체와 `aiColorsRevision`을 거기서 observe | 미리보기 같음, `testSidebarPin`·`testSidebarProjects`·`testWorkingChats`·`testUnreadChats` 통과, ChatView에 사이드바 전용 객체(folds·approvals·knowledge·outside·folderSources) 사용 0(rg). pin·connect·sync는 body가 계속 쓰고, todos·projectInfo는 E1e(`soloHeader`) 뒤 0 |
| E1d | [E1d] ChatComposer 하위 View | E1c2 | 입력 1535~2092 + 칩 2257~2450 + `teamSettings`·팀 controls·`ParticipantDropDelegate` → `struct ChatComposer<Model>`(ChatComposer.swift). 포커스(`focusRequest`)는 그대로 | 미리보기 같음, `testRoomDrafts`·`testQueuedMessages`·`testPickedRoute` 통과, 실기 항목(@·/ 목록, 칩, 팀 설정, 보내기, 대기열)을 미확인으로 기록 |
| E1e | [E1e] ChatHeader·ChatTranscript | E1d | `soloHeader` → `struct ChatHeader<Model>`(ChatHeader.swift), `transcript`·스크롤 → ChatTranscript.swift(ChatView extension, 스크롤 identity 유지) | ChatWindow.swift가 창 조립만 남음, `testShownTurns`·`testChatFind` 통과, 미리보기 같음 |
| E3a | [E3a] TurnContext 값 도입(forwarding) | E2 | TurnContext.swift(`TurnContext`, `TurnPictures.copy()`, `TurnShared`), Discussion `var turn`, `active*`·그림 변수 → forwarding, worker 복사 한 줄, 5절에 목록 두 개(답 밖 읽기·쓰기, closure 안 쓰기) | worker 그림 번호가 host와 독립인 테스트 한 줄 통과, 목록 두 개가 문서에 있음 |
| E3b | [E3b] hard·picks를 호출 인자로, models는 turn.models | E3a | 먼저 옛 코드로 각 경로의 hard·picks를 기록하는 테스트, 그다음 스레드 사전 삭제, `ChatModelAccess.answer(…hard:picks:)`, 가짜 구현 인자 추가, `models.` 호출 → `turn.models.` | 기록 테스트가 바꾼 뒤에도 같음, `rg threadDictionary app/modules/AIChat` = 0 |
| E3c1 | [E3c1] 회의 실행이 TurnContext를 인자로 | E3b | `runMeeting`·`holdMeeting`(새 TurnContext: models·자식 토큰·heldBy)이 `turn`을 받고 `self.active*`를 안 읽음 | Meeting.swift에 `active[A-Z]` 0(rg), `testAutoMeeting`·`testMeetingTool`·`testMeetingFold` 통과 |
| E3c2 | [E3c2] 토론 실행이 TurnContext를 인자로 | E3c1 | `runDebate`·`runVote`·`runCollaboration`·`runSequential`·옛 mode 1 `run` | Debate·Vote·Collaboration에 `active[A-Z]` 0, mode2 mode 2·3·4 사례·`testCollabLog` 통과 |
| E3d1 | [E3d1] 자료·판정 쪽이 TurnContext를 인자로 | E3c2 | Attachments(자료·그림 묻기), Route(`opinionView` 경로), ChatGoal 1곳 | 그 파일들에서 `active[A-Z]` 0, `testDocumentsProject`·`testRouteJudged`·`testOpinionDigest`·`testChatGoal` 통과 |
| E3d2 | [E3d2] Solo 쪽이 TurnContext를 인자로 | E3d1 | `runSolo`와 Peer(`beginPeer`)·ProjectChat의 Solo 경로 | 그 파일들에서 `active[A-Z]` 0, `testPeerReview`·`testSoloContextGrows`·`testProjectWork`·`testFullAuto` 통과 |
| E3e | [E3e] active* forwarding 지우기 | E3d2 | Discussion의 forwarding 계산 속성 삭제, 남은 호출부 고치기(`finish`가 turn을 받음, `runCancellation`은 worker 변수로 남김) | `rg "var active[A-Z]" app/modules/AIChat` = 0 (I3) |
| E4a1 | [E4a1] ChatNavigation: 찾기·검색·스크롤 | E1e | ChatNavigation.swift, Discussion의 `objectWillChange` 전달, find·sidebar search·shownTurns 상태와 그 호출부(ChatFind·ChatSearch·ChatTranscript·ChatSidebar의 Binding) | 미리보기 같음, `testChatFind`·`testChatSearch`·`testShownTurns` 통과, docs/api 변화 0 |
| E4a2 | [E4a2] ChatNavigation: 패널·입력 보조·드래그 | E4a1 | 패널·mention·slash·draw·드래그·children·`inputHeight`·`teamSettingsOpen`, `currentID.didSet`이 navigation 함수 부르기 | 미리보기 같음, `testSidebarPin`·`testChatNotes`·`testSubRoomScreens` 통과, docs/api 변화 0 |
| E4b | [E4b] ConversationStore: 초안·안 읽음 | E4a2, E3e | ConversationStore.swift에 `RoomDraft`·drafts 저장/읽기, unread 저장/읽기·`markSeen`·`noteFinished`. `draft`·`pendingImages` 등 입력 내용의 자리 결정(6절 표) | `testRoomDrafts`·`testUnreadChats` 통과, 저장 파일 형식 같음 |
| E4c1 | [E4c1] ConversationStore: 바꾸기 | E4b | `change`·`changeTurn`·`changeWriting`(부분 저장 조절은 worker에 또는 방별), rename·pin | `testQueuedMessages`·`testMoveChatToProject`·`testFinishedTodoCleanup` 통과, 두 채팅 동시 답의 부분 저장이 서로 안 막힘(테스트 한 줄) |
| E4c2 | [E4c2] ConversationStore: conversations 저장소와 facade | E4c1 | `conversations` 저장소를 store로, Discussion은 forwarding + store `objectWillChange` 전달 + `conversations.didSet` 유지, `$conversations` 사용처 rg. 사이드바는 SidebarFeed만 관찰한다. ConversationStore로 옮길 때 feed의 입력만 바꾼다. | `testDeviceSync`·`testReuseBlankProjectChat`·`testChatNotes` 통과, S1 변화가 있으면 snapshot + MODULES.md 이유 한 줄 |
| E4d | [E4d] RunScheduler 분리 | E4c2 | RunScheduler.swift(workers, 대기열, steering, runFinished/afterRun, worker 만들기 4곳), `RunSchedulerHost` protocol | `testTodoStartRace`·`testTodoConcurrency`·`testQueuedMessages`·`testStartTurn` 통과, main.swift·TodoChatsApp 그대로 빌드, Discussion.swift 줄 수 기록 |
| E5a | [E5a] ChatRun·RunHost 측정과 정의 | E4d | 실행 파일들이 Discussion·ChatRecords에서 쓰는 이름 재측정, ChatRun.swift(`ChatRun`, `RunHost`), Discussion이 RunHost를 따름 | `RunHost` 요구사항 수와 이유를 7절에 기록, 동작 변화 0 |
| E5b | [E5b] MeetingRun + MeetingRunner | E5a | `runMeeting`·`holdMeeting` → `MeetingRun`·`HeldMeetingRun`, KnowledgeReview·ProjectMemoryCleanup은 `MeetingRunner.runBackgroundMeeting`으로, public `meets`·`autoPicked`는 Discussion.swift 본체로, `runDebate`는 임시로 RunHost 줄, Meeting.swift `own` 줄 삭제 | Meeting.swift에 `extension Discussion` 0, 두 파일의 단어 `Discussion` 감소 수 기록, `testAutoMeeting`·`testMeetingTool`·`testMeetingFold`·`testKnowledgeReview`·`testProjectMemoryCleanup` 통과 |
| E5c1 | [E5c1] DebateRun·VoteRun | E5b | `runDebate`·`runVote` → 실행 값, startTurn 가지와 E5b의 임시 `runDebate` RunHost 줄을 `DebateRun`으로, own 줄 삭제 | Debate·Vote에 `extension Discussion` 0, mode2 mode 3·4 사례 통과 |
| E5c2 | [E5c2] CollaborationRun·SequentialRun·LegacyRun(뒤 둘은 8-2에서 삭제) | E5c1 | `runCollaboration`·`runSequential`·옛 mode 1 `run` → 실행 값(`request`는 `turn.answer`로), own 줄 삭제 | Collaboration에 `extension Discussion` 0, mode2 mode 2 사례·`testCollabLog`·`testOpinionDigest` 통과 |
| E5d | [E5d] 위임 → SplitScheduler | E5c2 | 부분 방 실행·합치기와 `splitRecords`·`splitPlans` → `SplitScheduler`, 화면 확장은 View로 바꾸거나 이유와 함께 목록에 남김 | Delegate.swift에 `extension Discussion` 0, `testDelegate`·`testAgentRooms`·`testSubRoomScreens`·`testTodoSplitExecution` 통과 |
| E5e1 | [E5e1] Solo.swift의 실행 아닌 helper 빼기 | E5d | 화면·설정 함수, `spaceLock` 등을 주인 파일·타입으로 | Solo.swift 줄 감소 기록, `testSpace`·`testStartTurn`·`testLocalLeadPicked` 통과 |
| E5e2 | [E5e2] SoloRun | E5e1 | `runSolo`와 Solo 전용 실행 helper → `SoloRun` | Solo.swift의 실행 부분에 `extension Discussion` 0(남는 확장은 이유 기록), `testSoloContextGrows`·`testPeerReview`·`testRouteJudged`·`testPickedRoute`·`testFailureRecovery` 통과 |
| E5f | [E5f] Goal → GoalScheduler, I2·I4·I6 확인 | E5e2 | `goalAfterRun`·`resumeGoal`·`pauseGoal`·`continueGoal`·`dropGoal` → `GoalScheduler`, ChatGoal.swift own 줄 삭제 | ChatGoal.swift에 `extension Discussion` 0, 남은 E2 `own` 줄마다 이유, Discussion에 남은 덩어리 기록, `testChatGoal`·`testTodoGoal`·`testTodoRunModes` 통과 |
| E6a | [E6a] Knowledge 묶음 재측정 probe | E5b (권장 E5f) | `tools/probes/aichat_split_measure.py`(three_part_measure 함수 재사용, `KEEP`에 AIChat, `--bundle knowledge`, `--with UsageShare`, 입구 포함/제외 두 줄), 실행, `docs/aichat-split-measure.md`에 "재측정 (E6)" 절 | 같은 HEAD에서 두 번 실행한 출력이 같음, (a)~(e) 숫자가 문서에 있음, three_part_measure.py를 고쳤으면 그 출력이 전과 같음 |
| E6b | [E6b] AIKnowledge GO/NO-GO 판정 | E6a | 8절 K1~K6을 하나씩 판정해 표로, GO면 옮길 파일·새 public 이름·seam·snapshot struct 목록과 모듈 만들기 TODO 초안, NO-GO면 실패 기준과 바꿀 일 | `docs/aichat-split-measure.md`에 판정 표와 결론(GO/NO-GO), 이 문서 0.1 I7 확인, THREE_PART_PLAN E절에 결과 한 줄 |

---

## 12. Part 규칙 (라운드 3, P1)

- 위치·조립: `app/modules/AIChat/Parts/ChatParts.swift` (`struct ChatParts`, `static func make() -> ChatParts`). 4층: 1 기반(저장·초안·안읽음·그림), 2 실행(턴·회의·실행), 3 협업(위임·목표·ask_ai), 4 화면.
- (a) 부서는 아래층만 직접 부른다.
- (b) 위층·Discussion이 필요하면 그 부서의 `XxxDeps` struct에 좁은 closure로 받는다(Discussion 객체를 통째로 받지 않음).
- (c) 서로 필요한 closure(순환)는 Late 방식: `make()`가 모든 부서를 층 순서대로 만든 뒤 마지막에 연결한다.
- (d) 부서는 SwiftUI를 import하지 않는다(4층 화면 제외). 나중에 1~3층을 `AIChatCore`로 옮기기 위해서다.

## 13. S3a 사이드바 표시값 대조

기준 ea79bb7. 아래 숫자는 `ChatSidebar.swift` 줄 번호, R은 `ChatSidebarRows.swift`다.
`discussion.` 128 + 7곳(같은 줄의 중복·바인딩·동작 포함)을 멤버별로 묶었다.
`rows`는 listedConversations 순서이며 각 Row에는 해당 방의 Children이 딸린다.
S3a에서는 기존 View의 관찰과 동작을 그대로 둔다.

| Discussion 표시용 참조 | 줄 | SidebarState 또는 Row 필드 |
|---|---|---|
| listedConversations | 34 | rows (meetingOf 제외, 고정 우선), newestIDs (그룹·최근 순서) |
| sidebarSearching | 35,37,39,53,75,83,137 | sidebarSearching |
| sidebarSearch | 37,56,136,726 | sidebarSearch (56 입력 바인딩 포함) |
| searchSide / searchKind | 각각 35,138 / 35,139 | searchSide / searchKind |
| importingMaterials | 73,95,166,214,352,554,569,720,799,836,913,R151 | importingMaterials |
| running | 95,352 | running |
| viewingRemote | 107,161,304,432,645,748,820,R134 | remoteID (chat.id) |
| viewingBoard | 107,304,432,479,645,R134 | viewingBoard |
| viewingAssistant / viewingSpace | 각각 304,645,R134 | viewingAssistant / viewingSpace |
| current.meetingOf?.room | 107,432 | currentParent |
| currentID | 107,161,304,432,597×2,604,610,645,R134 | currentID |
| conversations | 193,221,634 | rows, workingIDs, unreadAt, waitingForInput, failed, answering |
| runningRooms | 193,198,222,372,384,421,493,494,554,651 | runningRooms (행별 running과 전체 개수) |
| stoppingRooms | 194 | stoppingRooms |
| unreadRooms | 221 | unreadAt (유무와 정렬) |
| inboxShown | 291 | inboxShown |
| stoppingJobsForDeletion | 372,567 | stoppingJobsForDeletion |
| configuration(of:).mode | 378 | mode (이동 대상 메뉴) |
| openTodoChat | 417,451,597 | openTodoChat |
| runningTodoRooms | 421,452 | runningTodoRooms |
| boardProject | 479 | boardProject |
| unlockedParts | 549 | project, enterpriseLock, children.items의 enterpriseLock (목록 잠금은 todos) |
| meetings / subRooms | 589,590 | children.items의 id·kind·createdAt·title, subs, meetings, agents |
| agentRunning / childWorking / meetingRunning | 592,595,623 | 각 Child.working, children.working |
| childrenShown | 596 | childrenOpen, childrenClosed, children.hasOpenSplit, currentID, children.working |
| meetingsAll | 602 | meetingsAll |
| splitBadge | 675 | splitBadge, waitingForApproval (677 직접 요청 포함) |

| 간접 입력 | 줄 | 비교하는 값 |
|---|---|---|
| Conversation, SidebarProjects.group, ChatSearch.passes | 34–41,146,359,366,648–672,695,711 | id, title, pinned, project, hasContent, turnCount, enterpriseLock, shareToDevices, updatedMinute. 분 안에서 실제 순서가 바뀌면 newestIDs가 바뀐다. |
| WorkingChats.list, UnreadChats.list | 193–194,221–222 | workingIDs는 askedAt 순서, unreadAt은 완료 시각. 대기·실패 여부도 구분한다. |
| Inbox.of | 274 | waitingForInput, failed, jobFailed, stoppedSplits와 runningRooms. TODO·로그인·지식 등은 별도 관찰 영역이다. |
| answering | 634–640 | answering은 partialBy → answerOrder의 단일 provider → status·마지막 speaker 순이다. |
| SubRoomRow, meetingRow, AgentRoomRow | 601,605,612,619–627 | Child.kind에 하위방 번호·상태·시작·이름·목표, 회의 구분, 에이전트 종류·설명·종료 상태·도구를 둔다. |
| discussion 객체 전달 | 47,52,65,87,99,557,601,612,620 | 하위 View의 독립 관찰은 유지한다. 검색 결과 본문과 회의 질문은 원본에서 표시한다. |

| 동작 전용 (비교 제외) | 줄 |
|---|---|
| viewingAssistant 쓰기, newConversation | 49,50 |
| sidebarSearching·sidebarSearch 초기화, searchSide·searchKind 초기화, 검색 열기 | 58×2,59×2,67 |
| linkProjectFromSidebar, newEmptyProject, newProjectFromMenu | 90·344,342,343 |
| openResult, markSeen, open, inboxShown.toggle | 163,227·269,246·333·709·R148,275 |
| rename, togglePin, markTodoDone, openChatFolder, toggleShareToDevices, delete | 357,359,362,364,367,371 |
| moveChat, openBoard | 382·407,533·536·542·543 |
| askToLockProject, disconnectProjectFolder, deleteProject, openOrAddProjectChat | 552,564,566,576 |
| meetingsAll.insert, toggleChildren, openRemote | 607,683·708,833 |

### S3b 연결 시 유지할 관찰 범위

- Feed는 Discussion 변경과 ProjectCenter의 행별 허가 표시를 합친다. 알림함의 허가 **건수**(같은 방의 여러 요청 포함)와 만료 건수는 기존 `@ObservedObject approvals`를 유지해 `Inbox.of`에서 읽는다. `ChatInputRequest.pending`은 meetingOf 또는 subOf가 있으면 nil이다.
- `model` 관찰도 유지한다. 계정 변경만으로도 answerOrder의 provider가 달라질 수 있으므로 링은 현재 model로 해석한다. 요약의 answering은 Discussion에서 답하는 AI가 바뀌는 것을 감지하는 값이다.
- 시간 경과 자체는 willChange를 보내지 않는다. S3b에서는 닫힌 split의 완료 배지 만료(마지막 종료 + Discussion.doneShown)와 날짜 툴팁의 자정 전환을 해당 View에서 시계에 따라 다시 평가한다. S3a는 다음 신호가 올 때 splitBadge를 다시 계산한다.
- 회의 첫 질문은 openMeeting에서 생성과 함께 설정되고 스트리밍으로 바뀌지 않는다. 회의 줄은 원본 질문을 읽어 표시한다. 질문을 나중에 편집하는 기능이 생기면 그 줄에서 편집도 관찰해야 한다.
