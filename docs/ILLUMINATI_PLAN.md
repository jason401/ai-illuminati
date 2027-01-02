# 로컬 모델을 "Illuminati" AI 하나로 (계획)

목표: 이 Mac의 모델들(Ollama·MLX·로컬 서버)을 따로따로 된 계정 대신 **Claude·ChatGPT·Gemini와 같은 급의 AI 하나,
"Illuminati"** 로 다룬다. Illuminati 안에는 모델이 여러 개 있고, 기본은 **자동**으로 고른다.

결정 (2026-12-03, 사용자):
- 터미널 명령만 따로 붙이는 게 아니다. 앱 안에서도 **다른 AI와 똑같이** 다룬다(설정 한 줄, 자동으로 부르기, 회의·투표·
  ask_ai·검수·TODO). 모델 크기에 따라 뺄 것은 나중에 정리하고, 지금은 클라우드 AI와 같다고 보고 진행한다.
- 화면 이름에 "로컬"·"내 Mac"을 붙이지 않는다. 다른 AI처럼 `Illuminati`, 모델은 옆에 작게(`Illuminati · Qwen3 8B`).
- 모델 크기별 차이(안내문·도구·대화 길이)는 **크기를 보고 자동**으로 정한다. 모델별로 사람이 고르는 칸은 없앤다.
- 모델도 **자동**: 설치된 모델이 여럿이면 지금 메모리 상황을 보고 고른다. 한 번 고르면 그 채팅·TODO에서는 고정.

관련 문서: [LOCAL_AGENT_PLAN.md](LOCAL_AGENT_PLAN.md)(손·도구, 0~8단계 끝남). 이 계획은 그 위에서 "누가 일하는가"를
바꾼다. 실행 코어(`AIRuntime/LocalAgent.swift`)와 도구 경로(RunConditions → ToolHub·workspace_mcp)는 그대로 쓴다.
계획은 ChatGPT(개인)·Gemini의 코드 검토(2026-12-03)를 반영했다.

## 지금 구조와 문제

- `Account.Provider.ollama` 계정이 **모델마다 하나**: `ollama-local`(Gemma 4 E4B), `ollama-12b`(둘은 `model`이 비어 있고
  id가 모델을 말함), `ollama:<model>`, 로컬 서버·MLX(`server`, `serverCommand`, 두 대면 id에 `-pair`).
  (`AIAccounts/Accounts.swift:22`, `AIRuntime/Local.swift:13-36`, `AIRuntime/LocalMLXCluster.swift:61-71`)
- 그래서 설정이 모델마다 따로다: 인터넷·터미널 등(`aiCapabilities.<capability>.<id>`), 손(`localHands`),
  생각(`localThinking`), 안내문(`localPrompt`), 자동으로 부르기(`autoTeamPicks`), 그림 담당(`pictureMakersOn`) 등.
  2026-12-03 Gemma가 날씨 검색을 못 한 원인이 이것: `ollama-local`에만 "인터넷 끔"이 남아 있었다.
- 앱이 로컬을 클라우드와 다르게 다룬다: 자동 팀·회의에서 빠지고(`Discussion.meets`), 검수를 안 하고(`Solo.crew`),
  자동으로 부르기 기본값이 끔이고, 클라우드가 다 떨어졌을 때만 마지막으로 답한다(`lastResort`). 아래 "다른 AI와 같게"의
  표가 바꿀 곳 전부다.

## 바꾼 뒤 모양

```
Illuminati  (계정 1개, provider rawValue는 그대로 "ollama")
 ├─ 권한·설정: 인터넷 · 터미널 · 손 · 화면/입력/앱 · 생각 깊이 · 자동으로 부르기 · 그림 담당 · MCP …  ← 전부 여기 한 번
 └─ 모델 목록 (AIRuntime 소유, accounts.json 밖)
      Gemma 4 E4B (Ollama) · Qwen3 8B (Ollama) · Qwen3.5 9B (MLX) · Raon-1 nano (MLX) · 큰 모델 (MLX 두 대) …
```

- **계정**: `Account(id: "illuminati-ai", provider: .ollama, name: "Illuminati")`. `Provider.title`은 `"Illuminati"`.
  id에 그냥 `illuminati`를 쓰지 않는 이유: 앱 MCP 서버 이름과 AI Face의 주체 이름이 이미 `"illuminati"`다
  (`AIWorkspace/Workspace.swift:72`, `AIIntegrations/FaceLink.swift:19`). Chrome 칸은 지금처럼 Claude 전용이라 없다.
- **모델 목록**: 새 파일 `~/Library/Application Support/AI Illuminati/illuminati_models.json`, AIRuntime의
  `LocalModel.registry`(`installed(timeout:)`라는 이름은 이미 있어서 피함)가 읽고 쓴다. 항목(`LocalModel.Spec`):
  - `id`: 옛 계정 id 그대로(`ollama-local`, `ollama:qwen3:8b`, `…-pair`). 서버 로그 파일·"앱이 시작한 서버" 기록·고정 모델은
    이 id로 구분한다(`LocalServer.swift:96,140`).
  - `model`(항상 채움: `ollama-local`·`ollama-12b`는 옮길 때 `LocalModel.variant`로 `gemma4:e4b`·`gemma4:12b`를 적음),
    `server`, `serverCommand`, 이름.
  - 재 둔 값: 크기(GB), 그림 읽기(`vision`), 도구 받기(`tools`: Ollama `/api/show`의 `capabilities`), 최근 속도(tok/s 몇 개).
    모르면 그림 = 못 읽음, 도구 = 받음(못 받으면 이미 한 답으로 돌아감)으로 본다.
  - 모델 창(`app/macos/LocalModels.swift`)은 계정 대신 이 목록을 더하고 지운다.
- **모델은 안내문을 만들기 전에 고른다.** AIChat이 `Discussion.briefPrompt`를 만들 때 이미 크기(`LocalModel.tier`)를 보므로
  (`AIChat/Solo.swift:712-725, 1029`), 답을 시작하는 곳에서 먼저 모델을 고르고 그 `Spec`을 안내문 조립과 `Answerer.ask`에
  같이 넘긴다.
- **설정과 모델을 섞지 않는다.** `Answerer`에 들어가는 Account의 id는 언제나 `illuminati-ai`. 그래서 `LocalHands.enabled`,
  `CloudEffort.level`, 권한(`AICapabilities`) 같은 설정은 늘 Illuminati 값이다. 모델에 관한 것(이름·서버·명령·크기)은 `Spec`
  인자로만 받는다. 옛 모델 id로 설정을 읽는 길이 남지 않게 테스트로 막는다.
- **답 기록**: `Local.ask`·`LocalServer.ask`·`LocalHands.answer`가 지금은 `.stats`만 보낸다. 여기서 `.model(이름)`도 보내서
  이미 있는 `ChatTurn.model`·`finalModel`에 실제 모델이 남게 한다. 화면에는 `Illuminati · Gemma 4 E4B`.
  손 경로도 `LocalStats.perSecond`를 채운다(지금 nil, `LocalHands.swift:106`).
- **메모리에 있는 모델 표시**: `Loaded.isFor`·`LocalModel.engine`·`LocalUsage.read`는 계정 하나 = 모델 하나를 가정한다
  (`Local.swift:241-258, 743-775`). 이걸 "Illuminati 계정이면 맞음, 엔진·이름은 `loaded`가 말하는 것"으로 바꾼다.
  채팅 칩(`LocalChip.swift:64,105`), 메뉴바(`main.swift:432`), 카드(`MenuCards.swift:58`)가 이걸 쓴다.
  `LocalUsage.read`는 목록 전체를 보고 "쓸 수 있는 모델이 하나라도 있는지"로 준비 여부를 낸다.

## 모델 자동 고르기 (메모리 기준)

클라우드 CLI도 기본 모델을 알아서 쓰고, 사용량이 떨어지면 낮은 모델로 내려간다. Illuminati에는 사용량 대신 **메모리**가
한계라서, 같은 생각을 메모리에 적용한다.

고르는 때: 채팅에서 Illuminati가 처음 답할 때, TODO를 시작할 때, 회의·투표·ask_ai로 불릴 때. **한 번 고르면 그 채팅
(또는 그 TODO)에 고정**한다. 모델을 중간에 바꾸면 다시 올리는 데 수 초~수십 초가 걸리고 말투·실력도 바뀌기 때문이다.
고정은 채팅 설정의 새 칸 `illuminatiModel`에 둔다(클라우드 모델 칸 `model`과 따로: 여러 AI를 같이 체크한 방에서 섞이지 않게).
다시 고르는 경우: 사용자가 바꿈 / 모델을 지움 / 새 질문에 그림이 붙었는데 그 모델이 그림을 못 읽음 / 다음 답을 시작할 때
그 모델이 지금 메모리에 안 들어감.

순서:
1. **후보**: 목록 중 지금 시작할 수 있는 것. MLX 두 대(`MLXCluster.isPair`)는 자동에서 빼고 이름으로 고를 때만(지금 규칙).
   그림이 붙으면 `vision`인 것만, 손·도구가 필요하면 `tools`인 것만.
2. **들어가는지**: 순서표를 받은 뒤(한 번에 한 모델만 답함) 잰다.
   - 쓸 수 있는 메모리 = 전체 − 지금 쓰는 메모리(`LocalGauge`: 앱+wired+compressed) + **앱이 내릴 수 있는** 로컬 모델의 몫
     (Ollama 모델, 앱이 시작한 서버; 사용자가 직접 띄운 서버는 앱이 안 내리니 빼지 않음, `LocalServer.swift:9`) − 여유분.
   - 그리고 GPU가 쓸 수 있는 한도(전체의 약 2/3~3/4, 지금 `fit`의 0.75)를 넘으면 안 들어감.
   - 필요한 메모리 = 무게(다운로드 크기 × 1.1) + **실제로 보낼 대화 길이**의 KV 몫. 지금 `memoryNeed`는 `+1.5 GB` 고정이라
     맞지 않는다: 크기 단계는 8K/16K/32K인데 손 경로는 64K를 쓴다(`LocalHands.swift:67,120`; 8B 모델 32K ≈ 4.8 GB).
     그래서 `memoryNeed(spec, context:)`로 바꾸고, 손 경로의 `num_ctx`도 같은 표에서 정한다.
   - 메모리 압력이 "경고" 이상이거나 swap이 늘고 있으면 한 단계 작은 쪽으로.
3. **고르기**: 들어가는 것 중 **가장 큰 단계**(L > M > S). 같은 단계면 지금 메모리에 올라와 있는 것(로딩 0초), 그다음 재 둔
   속도가 빠른 것. 재 둔 속도가 너무 느리면(예: 8 tok/s 미만) 한 단계 내린다.
   메시지 판정·제목·요약 같은 짧은 일: 메모리에 올라와 있는 모델이 있으면 그것, 없을 때만 가장 작은 것
   (짧은 일 때문에 채팅 모델을 내리지 않게, `Route.swift:327-335`와 같은 생각).
4. **하나도 안 들어가면**:
   - 앱이 스스로 고를 때(자동 답, 회의, 여러 의견, TODO): Illuminati는 그 차례에 "준비 안 됨"으로 빠진다.
   - 사용자가 Illuminati를 직접 부르거나 클라우드가 다 떨어졌을 때(`lastResort`): 가장 작은 모델로 시도하고 답 위에
     "메모리가 모자라 작은 모델로 답함"을 한 줄 남긴다.
5. **골랐는데 못 올리면** (2026-12-03 추가): MLX 도우미나 Ollama가 메모리 때문에 거절하거나 서버가 시작하다 멈추면,
   그 모델은 5분 동안 빠지고 같은 답에서 바로 다음으로 들어가는 모델이 답한다(직접 고른 모델도 같음, 최대 3개까지 시도).
   답 위에 "메모리가 모자라 A 모델 대신 B 모델이 답했어요" 한 줄, 채팅 고정(pin)은 B로 바뀐다(`Answerer.ask`,
   `Illuminati.bench`). 글이 이미 나오기 시작한 실패는 다시 하지 않는다.
   - MLX 모델은 도우미(`mlx_cluster.py check_memory`)와 같은 방식으로 잰다: free+inactive+purgeable 페이지 + 내릴 수 있는
     Ollama 몫 − 여유분(압력 정상이면 0.5 GB, 아니면 1.5 GB), GPU 한도는 36 GB 이하 Mac에서 2/3(`Room.availableMLX`).
     예전처럼 파일 캐시 전체를 빈 것으로 치면 6.6 GB 모델을 골랐다가 도우미가 4.4 GB만 있다고 거절했다.

화면: 모델 칩은 `Auto`가 기본, 펼치면 목록. 자동일 때 답 아래에 실제 모델이 보인다.
한계(솔직하게): 메모리는 고르는 순간의 값이다. 고른 뒤 다른 앱이 메모리를 많이 쓰면 느려질 수 있다. 그때는 다음 답에서
2번 검사로 다시 고른다.

## 크기별 자동 조정

지금도 `LocalTuning.swift`가 크기 단계(S <5B, M <16B, L)로 대화 길이·답 길이·sampling, 그리고 안내문 "자동"을 정한다.
이걸 Illuminati 전체로 넓힌다.
- 안내문: AI별 설정의 "안내문" 칸을 없애고 **항상 크기 자동**(S·M 짧게+사실, L 전체). `LocalModel.prompt`·`fullPrompt`는
  `localPrompt`를 더 읽지 않고 `Spec`의 크기만 본다. 짧게+사실에는 언어 줄이 있어 Gemma 영어 답 문제도 같이 없어진다.
- 생각: 모델별 `localThinking` 대신 다른 AI처럼 Illuminati의 "생각 깊이"(자동/낮음/중간/높음). `CloudEffort`가 지금
  `.ollama`를 거부하는 곳(`CloudModels.swift:261,286`)을 연다. 낮음 = thinking 끔, 그 위는 켬과 답 길이만 다르게.
- 도구: `LocalTuning.tools(tier)` 자리를 만든다. **지금은 모든 단계에 전부**(사용자 결정: 우선 다 열어 둠). 나중에
  채점기(`tools/local_agent_bench`)로 단계별로 무엇을 빼면 점수가 오르는지 재고 이 표만 채운다.
- 역할: 검수·TODO 주 작업자 같은 역할도 처음엔 막지 않는다. 같은 표에 "이 단계는 검수 안 함" 같은 줄을 나중에 넣는다.

## 다른 AI와 같게 다루기

| 곳 | 지금 | 바꾼 뒤 |
|---|---|---|
| AI별 설정 표 (`AISettingsGrid.swift`, `applies` 228-231) | 모델마다 한 줄, 안내문 칸, 터미널 칸 `—` | Illuminati 한 줄. 모델(Auto+목록)·생각 깊이·권한 칸이 다른 AI와 같음 |
| 자동으로 부르기 (`Discussion.autoPicked`, Meeting.swift:47) | 로컬 기본 끔 | 기본 켬 |
| 회의·여러 의견·투표 (`meets`, `meetingTeam`) | `.ollama` 빠짐 | 들어감. 직접 부를 때도 "Illuminati 켬"(`localEnabled`) 검사는 남김 (Meeting.swift:34) |
| 회의 진행자 (Meeting.swift:151) | 클라우드 우선 | 다른 AI와 같은 순위 규칙 |
| 자동 답 후보·TODO 짝 (`AutoPick.candidates` Solo.swift:93, `todoCrew` 58) | `.ollama` 빠짐 | 들어감, 순위는 아래 "자동 순위" |
| 검수·프로젝트 작업 (`Solo.crew`, `ProjectChat.eligible` 556, `Peer.kinds`는 A2a에서 삭제하고 `Peer.available`의 `isCloud`로 대체, `SplitScheduler.subTeam`) | 로컬은 검수 안 함, 하위방 안 감 | 다른 AI와 같음 |
| TODO (`TodoChatsApp.swift:32,52,121`) | `local-ok`만 | 다른 AI와 같음. 시작할 때 모델 고정 |
| 맥 조작 (`MacControl.enabled`, MacControl.swift:19) | `.ollama` 막힘 | 권한 칸을 따름 |
| ask_ai 받는 쪽 | 로컬 없음 | 들어감 |
| 이름·색 (`Debate.aiNames` 52, `AIColorWindow.name` 24) | Ollama/Gemma | Illuminati |
| 클라우드가 다 떨어졌을 때 (`lastResort`) | 메모리에 있는 Gemma, 아니면 첫 항목 | Illuminati + 위 4번 |
| 한 채팅에 로컬 하나 (`oneLocal`) | 모델 계정끼리 | Illuminati는 원래 하나라 규칙이 저절로 맞음 |

**자동 순위.** `AutoPick`은 "남은 사용량"이 많은 AI를 먼저 고른다. Illuminati는 한도가 없어서 그대로 두면 늘 1등이 된다
(느리고 메모리를 많이 씀). `AIUsage`에 가짜 숫자를 넣으면 메뉴바 막대가 늘 반 칸이 되고(`main.swift:359`) 다른 계산도
틀어지므로, **순위 규칙에서만** 따로 다룬다:
- 순서는 **넉넉한 클라우드 → Illuminati(메모리에 들어갈 때) → 넉넉하지 않은 클라우드**. 즉 `choose`의 "enough" 클라우드가
  있으면 그쪽, 없으면 Illuminati, 그것도 안 되면 지금처럼 조금이라도 남은 클라우드(Solo.swift:105-116).
- 지난번 답한 AI를 유지하는 규칙(`current`)은 Illuminati에게는 "넉넉한 클라우드가 없을 때만" 적용한다. 안 그러면 한 번
  Illuminati로 넘어간 채팅이 클라우드가 회복돼도 계속 Illuminati에 묶인다.
- TODO 짝(`todoCrew`)도 같다: 넉넉한 클라우드가 주 작업자, 검수자는 다른 종류의 넉넉한 클라우드, 없으면 Illuminati.
- 회의(`meetingTeam`)는 회사별로 한 자리씩 먼저 채우고 4석까지라, Illuminati도 메모리에 들어가면 한 자리를 받는다.
  "다른 AI와 같게"의 결과라 그대로 둔다(회의마다 모델 하나가 올라감). 지식 검토(`KnowledgeReview.swift:524-529`)의
  "회사 둘 이상" 조건에도 Illuminati가 하나로 센다.

## 옛 데이터 옮기기 (migration)

한 번만. **앱 시작 지점(App, `AppModel`이 계정 목록을 처음 읽는 곳)** 에서 한다. `AccountStore`(AIAccounts)는 아무것도
import하지 않는 모듈이라 AIRuntime 목록이나 앱 설정을 만질 수 없고, `AccountStore.load()`는 앱 시작 말고도 불린다
(`RunConditionsApp.swift:199`). 순서는 다시 돌려도 같은 결과가 나오게 짠다:
1. `accounts.json`을 `accounts.pre-illuminati.json`으로 복사(이미 있으면 그대로).
2. `.ollama` 계정들 → `illuminati_models.json`(옛 id, `model`은 항상 채움). 이미 있는 id는 덮지 않는다.
3. 계정 id로 저장된 설정을 Illuminati 값으로 합친다. "저장 안 함(기본값)"과 "일부러 저장함"을 구분한다.
   - 막는 쪽 설정(`mcpOffAccounts`, `mendeleyOffAccounts`): 어느 모델이든 **일부러 막아 둔 것은 그대로 막는다.** 몰래 풀리는
     일이 없게. AI가 쓸 수 있는 기능(`aiCapabilities.*`)은 2027-01-01부터 모든 AI 공통(`AICapabilities`, `capability.*`)이라
     옮기지 않고, 옛 AI별 값은 앱 시작 때 한 번 지운다. "옛 모델 설정에서 가져온 끔" 알림도 그때 없앴다.
   - 자동으로 부르기(`autoTeamPicks`): 사용자 결정("다른 AI와 같게")에 따라 **켬으로 시작**한다. 단 모든 옛 모델을 일부러
     끈 경우만 끔 유지.
   - 손(`localHands`), 그림 담당(`pictureMakersOn`), 메뉴바 표시(`menuBarHidden`): 하나라도 켜져 있으면 켬.
   - `localPrompt`·`localThinking`은 옮기지 않는다(자동으로 바뀜). 옛 키는 지우지 않고 그냥 안 읽는다.
4. 계정 목록에서 `.ollama` 계정들을 빼고, 그중 첫 번째 위치에 Illuminati 하나를 넣는다. `AccountStore.save`가 실패하면
   (false) 멈추고 다음 시작에 다시 한다. 모델이 하나도 없던 사람은 Illuminati를 만들지 않는다(모델을 추가하면 생김).
5. 모두 성공한 뒤에만 `illuminatiMigrated`를 저장한다.
6. 채팅·TODO 파일은 **한꺼번에 고쳐 쓰지 않는다.** 읽을 때 옛 id를 Illuminati로 바꿔 읽고(한 곳의 함수
   `LocalModel.alias(id)`), 다음에 저장할 때 새 id로 써진다. 바꿔 읽는 칸:
   - 채팅 설정: `memberIDs`, `accountIDs`, `soloAccountID`, `leadID`, `leaderAccountID`, `lastSoloAccountID`, `peerAccountID`,
     `voteSkippedIDs`, 대기 메시지 `mentions` (`AIChat/ChatRecords.swift:253-271, 378`)
   - 답: `Entry.accountID`(entries·moreAnswers·peerNotes), `finalAccountID`, `digestAccountID`, `answerOrder`, `partials`,
     `mentions`, `CollaborationTask.accountID` (`ChatRecords.swift:25-97`, `AIChatRecords/ChatValues.swift:83`)
   - TODO: `TodoList.accounts`, `TodoItem.workers` (`AIProjects/Todo.swift:129, 301`). 안 바꾸면 옛 로컬 TODO 목록이
     "고른 AI 계정이 모두 없어졌어요"(`TodoChatsApp.swift:122`)로 멈춘다.
   - 프로젝트 메모리 `account`(`ProjectMemory.swift:19`)는 표시용이라 그대로 둔다.
   - 바꿔 읽은 뒤 **중복을 지운다**(옛 모델 둘이 한 방에 있었으면 Illuminati 하나). `voteSkippedIDs`는 옛 모델 **전부**가
     빠져 있었을 때만 Illuminati를 뺀다.
   - 고정 모델: 그 방에서 쓰던 옛 모델(`leadID`·`soloAccountID`가 가리키던 것, 없으면 마지막으로 답한 것)을
     `illuminatiModel`에 적는다. 옛 답의 `model`이 비어 있으면 그 답의 옛 id로 모델 이름을 보여 준다. 그래서 모델을 지우거나
     채팅을 다시 저장해도 옛 답이 어느 모델이었는지 남는다.
7. 예전 앱으로 되돌리면: 예전 앱은 모델 없는 `.ollama` 계정을 Gemma 4 E4B로 읽는다(`LocalModel.variant`의 legacy[0]).
   다른 모델은 1번 복사본에서 되살린다. 이 정도는 받아들인다.

## 터미널 명령 `illuminati`

`tools/illuminati_agent`(지금은 채점용 `illuminati-agent`)를 다른 CLI처럼 쓰는 명령으로 키운다.
- 앱과 **같은 코어**(`LocalAgent`, `LocalTuning`, 자동 고르기, `illuminati_models.json`)를 쓴다. `illuminati -p "…"`,
  `--model auto|<이름>`.
- 앱 안에서는 지금처럼 같은 프로세스 안에서 코어를 부른다(허가 카드·Undo 백업·앱 도구·LocalStats가 프로세스를 넘지 않게).
  앱이 이 명령을 따로 띄우는 방식은 하지 않는다: 같은 코어를 쓰면 앱과 터미널의 실력 차이는 생기지 않는다.
- 터미널에서의 권한은 그 폴더 안 파일과 sandbox 안 터미널까지(앱의 허가 카드가 없으니까).

## 구현 상태 (2026-12-03, main)

1~5단계를 한 번에 넣었다. 계획과 다르게 한 곳:
- 채팅마다 고정한 모델은 채팅 파일의 새 칸 대신 이 Mac의 설정 `illuminatiPins`([방 id: 모델 id], 최근 400개)에 둔다.
  모델 목록이 Mac마다 다르고, 다른 Mac으로 동기화된 채팅은 그 Mac의 모델에서 고르면 되기 때문이다.
- 모델 고르기는 `Answerer.ask`가 답마다 한다(`Illuminati.resolve`). 안내문을 만드는 곳(`briefPrompt`, 회의 발언)도 같은 방
  id로 먼저 불러서 같은 모델을 받는다. 방이 없는 호출(회의·투표·ask_ai)은 1분 동안 같은 고른 결과를 쓴다.
- 메모리 계산: 무게(다운로드 × 1.1) + 대화 길이 몫(32K당 무게의 35%, 최대 3 GB). 한 번 답한 뒤에는 실제로 잰 메모리
  (`memoryGB`)와 속도(`speeds`)를 `illuminati_models.json`에 남기고 다음 고르기에 쓴다.
- 프로젝트: Illuminati도 같은 순위로 작업하고 검수한다. 다만 Git 도구가 없어서 클라우드 멤버가 있을 때만 작업을 맡는다.
  하위방(작업 트리에서 commit해야 함)과 변경 검수자(`Peer.choose`)는 클라우드만 그대로.
- TODO: 지금 규칙(local-ok 목록, 로컬만 고른 목록)을 그대로 쓴다. 클라우드 사용량이 없을 때 Illuminati 혼자 TODO를 끝내게
  하지는 않았다(검수·commit할 AI가 없음).
- 맥 조작(화면·마우스·앱)은 Illuminati도 AI별 설정의 칸을 따른다(처음엔 꺼짐).
- 생각 깊이는 지금의 `LocalThinking`(켬·끔, gpt-oss는 단계)을 Illuminati 한 줄에서 쓴다.

- 그림 모델(2026-12-15): Illuminati 아래에 같이 둔다. 채팅의 Illuminati 모델 메뉴에 글 모델 다음 "그림 모델" 칸(`picture:<repo>`,
  `ChatModelChoices`), 고르면 그 방 메시지를 `/draw`처럼 그대로 그린다(`Discussion.picturePick` → `startDirectPicture`).
  자동 고르기는 글 모델만 본다. AI가 그림을 부탁할 때는 AI별 설정의 Illuminati 그림 담당 `ImageEngine.order`(끔·마지막·먼저,
  기본 마지막)가 이 Mac의 자리를 정한다(`Discussion.pictureDrawers`): 마지막 = 사용량 넉넉한 클라우드 그림 담당 다음,
  모자란 담당 앞. 못 그리면 다음 담당으로 넘어가고, 이 Mac이 대신 그리면 답 아래에 적는다. 방마다의 🖼 스위치는 없앴다.
  `from:`·`edit:` 요청은 이 Mac만 그린다(클라우드는 그 그림을 못 봄). `ask_ai`·하위방·TODO 실행에는 아직 그림 규칙이 안 붙는다.

## 순서

| 단계 | 내용 | 끝났다는 기준 |
|---|---|---|
| 1 | `LocalModel.Spec`·`registry` + Illuminati 계정 + migration + 읽을 때 바꾸기(alias) | 옛 accounts.json·UserDefaults·채팅·TODO 시험 자료로 migration 테스트 통과(막은 설정 유지, 중복 없음, 다시 돌려도 같음), 옛 채팅이 같은 모델로 답함 |
| 2 | 모델을 먼저 고르고 `Spec`을 넘기기, `.model` 기록, `Loaded`·`LocalUsage`·칩·메뉴바 | 답에 `Illuminati · 모델`, 옛 모델 id로 설정을 읽는 길 없음(테스트) |
| 3 | 설정 표·모델 창·채팅 칩 | AI별 설정에 Illuminati 한 줄, 안내문 칸 없음, 터미널 칸 `—` 없음 |
| 4 | 메모리 자동 고르기 + 고정 + `memoryNeed(context:)` | 가짜 메모리 값으로 고르기 테스트(큰 것 우선·GPU 한도·압력 경고·안 들어감·메모리에 있는 것 우선·짧은 일·그림·고정·다시 고르기) |
| 5 | 다른 AI와 같게(표) + 자동 순위 | 자동 답·회의·투표·검수·TODO·ask_ai·하위방 테스트에 Illuminati, 클라우드 회복 시 클라우드로 돌아감 |
| 6 | 크기별 표 자리(`LocalTuning.tools`) | 지금은 전부 켬, 표를 바꾸면 도구 목록이 바뀌는 테스트 |
| 7 | 터미널 `illuminati` | 채점기가 `illuminati -p`로 돌고 앱과 같은 점수 |
| 8 | 실제로 써 보기 | 설치 앱에서 Gemma·Qwen으로 날씨 검색, 파일 고치기, 회의 참가 |

1~5는 한 번에 main에 넣는다(중간 상태로는 설정이 반쯤 옮겨진 앱이 되기 때문). 6~7은 따로.
모든 테스트는 `AI_ILLUMINATI_TEST_HOME`의 임시 폴더에서만 한다. 실제 accounts.json·UserDefaults는 건드리지 않는다.
새 public 이름(`LocalModel.Spec`, `registry`, `alias` 등)은 이유를 `docs/MODULES.md`에 적는다.

## 정하지 않은 것 (써 보고 정함)
- 속도 하한(8 tok/s)과 여유 메모리 크기: 실제 Mac mini M4 / MacBook Pro에서 재고 조정.
- 크기별로 빼는 도구·역할: 채점기 결과로.
- Illuminati 색과 아이콘: 지금 로컬 색을 그대로 쓰고 나중에.
