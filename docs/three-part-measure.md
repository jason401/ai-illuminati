# 세 묶음 계획 출발 숫자 (P0-1 + M7, 2026-12-25, HEAD 77c2fa1)

`docs/THREE_PART_PLAN.md` P0-1과 `docs/MODEL_HUB_PLAN.md` M7을 같이 쟀다. 코드는 바꾸지 않았다.
다시 재기: `python3 tools/probes/three_part_measure.py` (모듈을 임시 폴더에 빌드하고 AST를 읽어서 약 4분). 같은 HEAD에서 두 번
돌린 출력이 바이트까지 같다. 아래 숫자는 모두 그 출력에서 옮겼다.

## 요약 (예비 판단)

**D0 재측정(35/40) 결과는 맨 끝 "D0 재측정" 절에 있다: AICloud·AILocal NO-GO. 대신 파일 이름 접두사로 정리한다.** 아래 표는 P0-1 때의 예비 판단이다.

GO 기준(M7): 방향마다 새로 public으로 여는 이름 30개 이하(중첩 타입은 바깥 타입으로 묶음), cloud↔local 직접 참조 없음.

| 후보 | 예비 판단 | 근거 |
|---|---|---|
| **AIEye** (C1~C4: Eye 코어 17 + MacControl + MacElements + EyePrompt/EyeBench, App Eye 3파일은 App에 남음) | **GO** | AIEye가 새로 열 public 0. App이 쓰는 96개(AIIntegrations public 90 + EyeCloud public 6)는 이미 public이다. AIRuntime에 남는 `EyeCloud.decide/check`가 프롬프트 부분 internal 5개(중첩 묶음)를 쓰는데, C1 계획대로 closure로 넘긴다. Eye가 남은 쪽 internal을 쓰는 건 2개: `EyeEngine.Answer.init`(C1의 `EyeAnswer`로 없어짐), `EyeCloud.parts`(EyeBench의 `measured`가 씀. 사본을 두거나 같이 옮김). AIIntegrations 나머지 파일과는 서로 0 |
| **AIEye C5** (App Eye 3파일까지) | **조건부** | 그대로면 App 나머지가 Eye 파일의 internal 38개(타입 이름까지 중첩 묶음 46)를 써서 30 초과(Settings 27, main.swift 15, 겹침 포함). `EyeSettingsTab`(Settings.swift 710~820행)을 같이 옮기면 AST로 16개(타입 이름 단어 일치까지 24 이하). 단, Eye 설정 화면이 App의 설정 틀 뷰 `SettingsCard`·`SettingsRow`·`SettingsPage`를 쓴다. AIEye는 App을 import할 수 없어서 내용 뷰만 AIEye에 두고 틀은 App이 씌워야 한다 |
| **AILocal** | **조건부 GO** | 창구(common)가 local internal을 쓰는 건 19개(≤30). 막는 것 3개: `Local.swift:684`의 `CloudEffort.title`(local→cloud 직접 참조 1), `LocalWeb.swift:116`의 `Answerer.ask`(local이 클라우드 계정에 웹 검색을 맡김. 주입으로 바꿔야 함), D1의 실행 계약 값 이동 |
| **AICloud** | **NO-GO (지금)** | 창구가 cloud internal 45개를 쓴다(30 초과). 전부 `Answerer.swift` 한 파일에서 나온다: `SteerLink` 13(타입 + 멤버 12), `CodexTurn` 10, `NativeSessionCall` 9, `CloudModels` 5, `CloudModelCatalog` 3, `CodexAppServer` 2, `SteerChannel` 2, `CloudEffort.apply` 1. M9(CLI 어댑터)가 `askOnce`의 provider 분기를 어댑터로 옮기면 이 이름들은 AICloud 안으로 들어가니, D0에서 다시 잰다 |
| **EyeCloud** | Eye 쪽으로 | AIRuntime 안에서 EyeCloud를 쓰는 곳 0(말단). EyeCloud는 cloud public 9개, `EyeEngine`(internal init 2), `Answerer.chatDir`(internal)만 쓴다. C1의 분리가 맞다 |

## 방법

`docs/aichat-split-measure.md` "Method"(S2)와 같다.
- `zsh tools/build_modules.sh`로 모듈을 임시 폴더에 빌드하고, AIRuntime·AIWorkspace·AIProjects·AIChatRecords·AIChat·AIIntegrations·
  AIAssistant 모듈과 App(`app/macos/*.swift`)을 각각 `swiftc -dump-ast`로 읽었다. 참조(`decl=`/`bind=`)마다 (쓰는 파일과 줄,
  선언, 선언 파일)을 얻는다. 선언은 선언 위치로 하나로 본다. import한 함수는 인자 이름 없이 찍혀서 이름만으로는 겹친다.
  property wrapper 저장소(`_x`), lazy 저장소는 원래 이름으로 센다. 함수 안의 지역 이름은 세지 않는다.
- 묶음 사이를 오가는 참조만 센다. extension에 선언된 이름은 그 extension이 있는 파일 것으로 센다.
- "이름" = 선언 하나(타입·멤버·case·init 각각 한 번). "중첩 타입 묶음" = 중첩 타입과 그 안의 모든 것을 가장 바깥 타입 하나로
  센다(M7: `Answerer.Failure.failed` → `Answerer`). GO 판단은 이 숫자로 한다.
- public = `docs/api/<Module>.txt`에 있음. App 이름은 모두 internal이다.
- 시그니처에만 쓴 타입은 AST에 참조로 안 찍히는 경우가 있다(예: AIWorkspace의 `-> LocalAgent.Output`). 그래서 상대 묶음의 internal
  최상위 타입을 주석·문자열을 지운 코드에서 단어로 한 번 더 찾았다(`check_module_dependencies.code_only`). 같은 모듈 안에서만
  찾는다(internal은 모듈을 못 넘음). 타입 자체가 AST에 없으면 멤버가 잡혔어도 타입 이름을 하나 더 센다. 이걸로 더 잡힌 것:
  M7에서 `CodexTurn`, `SteerLink`, `CloudModelCatalog`, `CodexAppServer`(common→cloud), `Zstd`(common→local), `GeminiEvents`
  (cloud→common). Eye에서 `EyeController`, `EyeModelCard`, `EyeOverlay`(App→Eye), `SettingsCard`, `SettingsRow`(Eye→App).
  단어 일치는 파일 단위라 Settings 탭 변형에서는 Settings.swift 전체를 App 쪽 글로 본다(그 변형의 숫자는 조금 크게 나온다).
- 1.2절 횟수는 1.2절처럼 단어 일치로 셌다. 주석·문자열을 지운 코드 기준이고, 원래 방식(주석 포함)은 [ ]에 적었다.
- 한계: dump를 정규식으로 읽은 것이고 index store가 아니다. AST가 찍지 않는 암묵 참조(일부 protocol witness)는 빠진다.
  앱 선언을 가리키지만 선언 위치가 안 찍힌 참조 474개는 어느 묶음인지 알 수 없어 뺐다.

## 1. 1.2절 표 다시 셈

| AIRuntime 타입 | AIChat | App의 Eye 파일 | App 나머지 | 그 외 |
|---|---:|---:|---:|---|
| `Answerer` | 31 [34] | – | 3 [6] | Workspace 1 [4] |
| `Illuminati.` | 68 [71] | – | 36 [45] | Projects 2 [3], Integrations 0 [2] |
| `ImageEngine` | 30 [34] | – | 17 [22] | |
| `PictureSettings` | 22 [25] | – | – | |
| `LocalModel` | 21 [24] | – | 121 [123] | |
| `CloudModels` | 23 | 5 | 7 | |
| `CloudEffort` | 13 [15] | – | 7 [9] | Projects 0 [1] |
| `MLXCluster` | 9 | – | 56 [57] | |
| `LocalGauge` / `LocalWatch` | 9 [13] / 3 | – / 1 | 7 [12] / 13 | |
| `LocalHands` / `LocalChat` / `LocalStats` | 8 [10] / 3 [6] / 6 | – | 4 [5] / – / – | Workspace 0 [2] (LocalHands, 주석) |
| `NativeSessions` | 6 [8] | – | 3 | Workspace 1, ChatRecords 2 |
| `CloudPick` | 4 [6] | 18 | – | |
| `EyeCloud` | – | 19 [24] | – | Eye 코어 0 [4] (주석뿐) |
| `EyeEngine` | – | 46 [47] | 22 | |
| `AIUsage` | 26 | 2 | 18 | |
| `DebateCancellation` | 44 | 7 | 23 | Projects 55, Workspace 7 |
| `RunConditions` | 8 [9] | 2 | 12 [13] | Projects 0 [1] |

표에 없던 public 타입 중 AIRuntime 밖에서 쓰이는 것: `AnswerProgress`(AIChat 11 [13]), `AgentProgress`(AIChat 2), `PictureMade`
(AIChat 7, ChatRecords 3), `SteerChannel`(AIChat 5), `NativeSessionCall`·`ReplyHeadline`(AIChat 1씩), `UsageWindow`(AIChat 1,
App 4), `GeminiUsage`(AIChat 1, App 1), `LocalServer`(App Eye 7, App 33 [36], Projects 1), `LocalAgent`(App 20, Workspace 15),
`LocalStorage` 19 [27], `TokenCounts` 16, `LocalThinking` 10 [11], `LocalWeb` 6 [9], `TokenEntry` 5, `CodexUsage` 4, `EyeCheck`
4 [5], `TokenSync` 4 [5], `ToolHome` 3, `TokenDevice` 3, `TokenLedger` 3 [4], `ClaudeUsage` 2, `ModelSources` 2 [3], `SearXNG`
1 [10], `LocalUsage`·`TokenFolder`·`TokenReport` 1(모두 App), `GeminiLinks`(App 2, Workspace 2), `NativePermission`
(Projects 5), `NativeVerdict`(Projects 3).

**provider 상수**(G8 식: `(?<![\w"/~])\.(claude|codex|gemini|ollama)\b` 또는 `\bProvider\.(…)\b`, 주석·문자열 지운 코드. [ ]는
주석·문자열 포함 `.claude` 등):

| 범위 | 코드만 [원래] | 파일별 |
|---|---:|---|
| AIChat | **191** [203] | Solo 42, Discussion 20, ProjectChat 18, ChatRecords 14, ChatWindow 13, Meeting 10, Peer 9, Route 9, Pictures 8, RemoteChats 8, TodoChatsApp 7, Debate 5, Attachments 4, CloudModelPicker 4, KnowledgeReview 4, ProjectMemoryCleanup 4, Delegate 3, Enterprise 2, Skills 2, SpaceView 2, AIColorWindow 1, ChatGoal 1, LocalChip 1 |
| App의 Eye 파일 | 6 [6] | EyeApp 4, EyeModelSettings 2 |
| Eye 코어 | 1 [1] | EyeHands 1 |
| MacControl (Eye 묶음) | 1 [2] | |
| App 나머지 | 99 [105] | Settings 21, main 14, AssistantApp 11, RunConditionsApp 11, AISettingsGrid 10, LocalModels 10, TokenStats 6, Login 5, MenuCards 3, TodoBoard 3, ToolHub 2, UsagePanel 2, PhoneAccess 1 |
| AIWorkspace | 12 [20] | Workspace 12 |
| AIProjects | 2 [3] | AskUser 1, Todo 1 |
| AIAssistant | 5 [5] | AssistantCenter 5 |
| AIChatRecords | 0 | |
| AIRuntime (비교) | 164 | |

1.2절과 달라진 것: AIChat provider 상수는 "약 200"이 아니라 코드만 191이다(주석·문자열 포함이면 203. 파일별 차이는 그 사이 17e9ed3의 변경도 섞여 있다).
Eye 묶음 전체는 8(App Eye 6 + EyeHands 1 + MacControl 1). 타입 횟수는 주석·문자열을 빼면 0~9 줄었다(가장 큰 차이는 `SearXNG` App 10 → 1, `Illuminati.` App 45 → 36). 순위는 그대로다.

## 2. M7: AIRuntime cloud / local / common / EyeCloud

| 묶음 | 파일 | 줄 |
|---|---|---:|
| cloud | CloudModelCatalog, CloudModels, CloudPick, CodexAppServer, NativeSessions, Steering | 1,731 |
| local | EyeCheck, EyeEngine, Illuminati, ImageEngine, Local, LocalAgent, LocalAgentTools, LocalGauge, LocalHands, LocalServer, LocalStorage, LocalTuning, LocalWeb, MLXCluster, ModelSources, PictureSettings, Zstd | 7,728 |
| common | Answerer, Cancellation, TokenSync, TokenUsage, Usage | 2,325 |
| EyeCloud | EyeCloud | 504 |

29개 파일 전부 어느 묶음에 들어갔다(남은 것 0).

| 쓰는 쪽 → 선언된 쪽 | 이름 | internal | public | internal, 중첩 타입 묶음 |
|---|---:|---:|---:|---:|
| cloud → local | 0 | 0 | 0 | 0 |
| cloud → common | 12 | 2 | 10 | 3 |
| cloud → EyeCloud | 0 | 0 | 0 | 0 |
| local → cloud | **1** | 0 | 1 | 0 |
| local → common | 23 | 2 | 21 | 2 |
| local → EyeCloud | 0 | 0 | 0 | 0 |
| common → cloud | 51 | 45 | 6 | **45** |
| common → local | 38 | 20 | 18 | **19** |
| common → EyeCloud | 0 | 0 | 0 | 0 |
| EyeCloud → cloud | 9 | 0 | 9 | 0 |
| EyeCloud → local | 5 | 2 | 3 | 1 |
| EyeCloud → common | 7 | 1 | 6 | 1 |

목표 구조(THREE_PART_PLAN 2.2)에서는 AIRuntime(= common, 창구)이 AICloud·AILocal 위에 있다. 그래서 방향마다 뜻이 다르다.

**common → cloud 45 (AICloud가 새로 열어야 할 이름. 전부 Answerer.swift에서 씀)**
- `CodexTurn`(타입) 그리고: answer, close(), endedAt, failure, feed, init(plan:prompt:cwd:input:permission:report:emit:), interrupt(wait:), start(), succeeded
- `SteerLink`(타입) 그리고: answer(_:cutAt:), channel, closeInput(), cutOff, end, init(channel:input:), initialize, line(_:images:), permission, results, saw, write
- `NativeSessionCall`: compacted, completed, directory, id, init(id:resume:directory:system:), nativeID, observe, resume, system
- `CloudModels`: apply(_:provider:model:), logged(_:provider:home:since:directory:), noteSeen(_:account:picked:generation:defaults:), reported(_:provider:events:), session(_:provider:)
- `CloudModelCatalog`(중첩 `State` 묶음), `CloudModelCatalog.read`, `CloudModelCatalog.shared`
- `CodexAppServer`(중첩 `Plan` 묶음), `CodexAppServer.plan(_:approvalForRequests:)`
- `SteerChannel.attach()`, `SteerChannel.detach()`, `CloudEffort.apply(_:provider:level:model:)`
- 이미 public으로 쓰는 것: `CloudEffort.level`, `CloudModels.model`, `NativePermission`, `NativeVerdict`, `SteerChannel`, `SteerChannel.init()`

**common → local 19 (AILocal이 새로 열어야 할 이름. Answerer 17, TokenUsage 2)**
- `Illuminati`(중첩 `Need.quick`, `StartFailure` 묶음), `Illuminati.bench(_:now:)`, `isBenched(_:now:)`, `measured(_:stats:)`, `movedNote(_:_:_:reason:)`, `quickKinds`, `resolved`, `squeezedNote`, `startFailure`
- `LocalModel.ask(…)`, `LocalServer.ask(…)`, `LocalHands.answer(…)`, `LocalChat.fitted(_:tier:)`, `LocalThinking.longWait`, `LocalThinking.thinks`, `MLXCluster.isPushed`, `MLXCluster.pushed`, `Zstd`(타입)·`Zstd.decode`(TokenUsage)

**cloud·local → common (AIModels로 내리거나 주입해야 할 것: D1 목록)**
- cloud가 씀: `AIUsage.leftNow/needsLogin`(CloudPick), `AnswerProgress`(CodexAppServer), `DebateCancellation.end/isCancelled`, `ToolHome.path/agyInstalled`(CloudModelCatalog, CloudModels), `CodexUsage.binary`·`GeminiUsage.googleReachable()`(CloudModelCatalog. Usage.swift의 쿼터 읽기라 D3에서 AICloud로 가면 내부가 됨), internal `Answerer.tomlString`(CodexAppServer), internal `GeminiEvents`·`GeminiEvents.conversation`(CloudModels. Gemini 어댑터로 감)
- local이 씀: `AIUsage`(+ internal `init(name:account:)`), internal `UsageWindow.init(usedPercent:resetsAt:)`(Local, LocalServer), `AnswerProgress`(activity, stats, text), `Answerer.Failure`(failed, timedOut. 5파일), `DebateCancellation`(attach, detach, end, isCancelled. 10파일), `RunConditions.searchOnly`(LocalWeb)·`thinkHard`(LocalHands), **`Answerer.ask`(LocalWeb)**
- 그래서 D1에서 떼야 할 타입: `AIUsage`·`UsageWindow`, `AnswerProgress`, `Answerer.Failure`, `DebateCancellation`, `RunConditions`, `ToolHome`. 여기에 `LocalAgent.Output`(AIWorkspace가 씀, 5절)을 더한다. `AgentProgress`는 묶음 사이에서 안 쓰인다.

**cloud ↔ local 직접 참조**: cloud → local 0. local → cloud 1: `CloudEffort.title`(public, `Local.swift:684`, 로컬 생각 수준 이름에 클라우드 수준 이름을 빌려 씀). 그리고 이름으로는 common이지만 `LocalWeb`이 `Answerer.ask(account, …, web: true)`로 클라우드 계정을 부른다(웹 검색 도구). 둘 다 D2 전에 끊어야 한다(수준 이름은 AIModels로, 웹 검색은 AIRuntime이 closure로 꽂기).

**EyeCloud**: AIRuntime 안에서 EyeCloud를 쓰는 곳 0. EyeCloud는 `CloudModels.choices`·`CloudPick.Pick`·`CloudPick.best`·`CloudPick.online`(public 9), `EyeEngine`(internal `Answer.init`, `Failure.init`), `Answerer.chatDir`(internal), `Answerer.ask/stream`, `RunConditions.picking/tagged`, `AIUsage.leftNow/needsLogin`를 쓴다.

## 3. Eye 묶음 후보 vs 나머지

묶음: AIIntegrations `Eye*.swift` 17개 + MacControl.swift + MacElements.swift + App의 EyeApp.swift·EyeModelSettings.swift·EyeOverlay.swift +
EyeCloud의 프롬프트 부분(`prompt`, `parseAll`×2, `parse`, `lines`, `object`, `answer`, `web`, `checkPrompt`, `reached`, `Reached`, `LineFeed`,
`shrunk`, 상수 `marks`, `most`, `alone`, `last`, `longest`, `timeout`, `checkTimeout`) = 9,164줄. `Reached`는 `reached`의 반환형이라 같이 넣었다.

중첩 묶음 숫자는 단어 일치로 더 잡힌 타입 이름을 포함한다.

| 변형 | 나머지 → Eye: 이름 / internal / 중첩 묶음 | Eye → 나머지: 이름 / internal / 중첩 묶음 |
|---|---|---|
| **C4**: App Eye 3파일 빼고 + EyeBench 부분 (7,438줄) | 108 / 7 / **5** (5는 모두 AIRuntime 안 EyeCloud) | 19 / 2 / **2** |
| 기본 (위 묶음) | 58 / 45 / **46** | 108 / 3 / 5 |
| + EyeBench 부분(`bench`, `measured`, `tag`, `Tag`, `benchNote`) | 60 / 45 / 46 | 106 / 4 / 6 |
| + EyeBench + Settings의 `EyeSettingsTab` | 34 / 23 / **24** | 108 / 6 / 8 |

**C4 변형**: App Eye 3파일이 App에 남으면, App이 Eye 코어를 쓰는 96개(AIIntegrations public 90: EyeApp 83, ToolHub 5,
Settings 4, EyeOverlay 1, RunConditionsApp 1 / EyeCloud public 6: EyeApp 3, EyeModelSettings 3)는 모두 이미 public이다. internal은 AIRuntime에 남는 EyeCloud
함수가 프롬프트 부분을 쓰는 5개(아래 목록)뿐이고, C1이 closure로 바꾼다. Eye 쪽은 AIAccounts·AILocalization public과
`EyeEngine`(public 3, internal `Answer.init`), internal `EyeCloud.parts`만 쓴다. 그래서 C1~C4의 새 public은 0이다.

**나머지 → Eye (기본)**
- AIIntegrations public 9(App의 ToolHub 5, Settings 4, RunConditionsApp 1): `EyeRun`, `EyeSpeech`, `EyeSpeed`, `MacControl`의 이름들. 이미 public이라 AIEye로 옮겨도 새로 열 게 없다. AIIntegrations의 다른 파일(MCP, Mendeley, Drive 등)은 Eye 묶음을 안 쓰고, Eye 묶음도 그쪽을 안 쓴다.
- AIRuntime 안(EyeCloud의 `decide`·`decideStreaming`·`call`·`check`)이 프롬프트 부분 internal을 씀, 중첩 묶음 5: `EyeCloud.LineFeed`(given, init, read), `checkPrompt(goal:done:screen:)`, `lines(_:screen:ms:)`, `reached`, `shrunk`. 그리고 public 4(같은 함수들이 쓰는 `prompt`, `parseAll`, `timeout`, `checkTimeout`). C1 과도기처럼 프롬프트·줄 파서를 closure로 받으면 import가 필요 없다.
- App 나머지가 App Eye 파일의 internal을 씀, 38(Settings 27, main.swift 15, 둘 다 4): `EyeController`의 busy, canTurnOn, chatBusy, choice, cloudLimit, cloudSource, display, handsAskAlways, handsOn, installHotKey(), instructions, isOn, limit, listenWhenMinimized, onState, openModels, panel, record, setHands(_:askAlways:), shared, shortcut, sound, speakAnswers, speed, state, turnOff(why:), turnOn(), voiceLanguage. `EyeModelCard.init(eye:)`, `EyeModelChoice.local`, `EyeOverlay`의 clearAll(), setStyle, shared, style, `EyeOverlayStyle.bgName/fgName`, `EyePanel.hide()`, `EyePanel.show(focus:)`.
  - main.swift가 쓰는 것(15): busy, canTurnOn, chatBusy, cloudSource, installHotKey(), isOn, onState, openModels, panel, record, shared, turnOff(why:), turnOn(), `EyePanel.hide()`, `EyePanel.show(focus:)`. 나머지 23은 Settings의 Eye 탭만 쓴다.

**Eye → 나머지 (기본)**
- AIAccounts·AILocalization·AIRuntime public 105: AIEye의 의존(AIAccounts AILocalization AIModels AIRuntime) 안이라 문제없다. AIRuntime 쪽 80여 개는 App의 EyeApp(72)·EyeModelSettings(17)가 쓰는 `CloudPick`, `CloudModels`, `EyeCloud`, `EyeEngine`, `LocalServer`, `LocalWatch`, `AIUsage`, `RunConditions`, `DebateCancellation`이다. C2에서 `ModelHub`로 바뀌어야 G8이 0이 된다.
- internal 3(+ 단어 일치 타입 `SettingsCard`, `SettingsRow` = 중첩 묶음 5): `EyeEngine.Answer.init(…)`(EyeCloud `answer`, C1의 `EyeAnswer`로 없어짐), App의 `SettingsCard.init(title:help:content:)`, `SettingsRow.init(title:info:content:)`(EyeModelSettings의 `EyeModelCard`). 뒤의 둘은 App 설정 화면 틀이라 AIEye가 import할 수 없다.
- EyeBench까지 넣으면 `EyeCloud.parts`(internal, `measured`가 씀)가 하나 더 생긴다. `parts`는 `midModel`·`supports`도 써서 AIRuntime에 남는다(A9). EyeBench가 자기 사본을 갖거나 `parts`를 같이 옮겨야 한다.
- AIChat·AIProjects·AIWorkspace 이름은 Eye 묶음이 하나도 안 쓴다. 그건 App이 closure로 넘긴다(4절).

**+ EyeSettingsTab 변형**: App 나머지 → Eye가 16(main.swift 15 + `EyeSettingsTab.init(model:eye:)` SettingsWindow 1). 대신 Eye → App이 `AppModel`(EyeSettingsTab의 `model` 인자. 탭 안에서는 안 씀), `SettingsCard`, `SettingsRow`, `SettingsPage`로 4. 설정 틀 뷰 3개를 어떻게 할지가 C5의 결정거리다.

## 4. C3: EyeController가 App에서 읽는 것

- `EyeController`(EyeApp.swift 148~793행, EyeModelSettings.swift 52~131행의 extension)가 App의 다른 파일 이름을 직접 부르는 곳은 **0**이다. AppModel도 직접 안 읽는다.
- App이 꽂는 closure **5개**(main.swift 202~215행): `record`, `onState`, `cloudSource`, `openModels`, `chatBusy`. 이 closure들이 읽는 이름이 seam이고 **16개**다.
  - `record`: `Discussion.recordEye(_:goal:line:)`[AIChat], `AppDelegate.discussion`
  - `chatBusy`: `Discussion.runningRooms`[AIChat], `AppDelegate.discussion`
  - `cloudSource`: `AppDelegate.model`, **`AppModel.accounts`**, **`AppModel.latestUsage`**
  - `openModels`: `AppDelegate.model`, `LocalModelsWindow.shared`, `LocalModelsWindow.show(model:tab:)`, `LocalModelStore.Tab.roles`
  - `onState`: `AppDelegate.model`, `AppDelegate.panel`, **`AppModel.updater`**, `Updater.resumeWhenIdle()`, `UsagePanel.content`, `UsagePanelContent.eyeOn`, `LocalWatch.shared`, `LocalWatch.refresh()`[AIRuntime]
- AppModel에서 읽는 이름은 3개다: `accounts`, `latestUsage`, `updater`.
- 계획(C3)이 예상한 "Eye 설정 값, 승인 카드"는 App에서 오지 않는다. 설정은 EyeController가 `UserDefaults.app`에 저장하는 자기 `@Published` 값이고, 승인 카드는 MacControl(Eye 묶음) 안에 있다.
- 그래서 `EyeAppLink`는 이 5개 closure를 protocol 멤버 5개로 바꾸면 된다(계정+사용량, 기록, 채팅 바쁨, 모델 창 열기, 켜짐 알림). 이미 closure라서 C3는 작다.

## 5. 그 밖에 잰 것

- **AIWorkspace가 AIRuntime에서 쓰는 것.** 1.3절 5번은 "둘뿐"이라고 했지만 더 있다. AST로는 `LocalAgent` 9곳, `DebateCancellation` 7곳, `Answerer` 1곳, `NativeSessions` 1곳(`NativeSessions.directory`, Workspace.swift:218)이다. 여기에 `extension GeminiLinks`(Workspace.swift:709, `tools/module_extensions.txt`에 허용된 줄)가 있다.
  - `LocalAgent.Output`: 15곳(단어). 생성 9곳(LocalShell 7, FileBridge 2)과 반환형 6곳(LocalShell 5, FileBridge 1). 반환형은 AST에 안 찍혀서 단어로 셌다.
  - `Answerer.chromeTools`: 1곳(Workspace.swift).
- **`DebateCancellation.attach(_:)`를 부르는 곳: 6곳.** Answerer, LocalStorage, MLXCluster(AIRuntime 3), FileBridge, Workspace(AIWorkspace 2), ProjectWork(AIProjects 1). D1에서 `ProcessCancel.attach`로 옮길 때 고칠 곳이 6줄이다. `SteerChannel.attach()`는 다른 함수라 뺐다.
- **`NativePermission`(Steering.swift 70~93행): 값을 나르는 struct지만 closure가 하나 있다.** 필드는 `tool: String`, `input: [String: Any]`, `summary`, `blockedPath`, `call`, `suggestions: [String]`, 그리고 `over: () -> Bool`(답이 끝나 아무도 안 기다리는지 묻기). 함수는 static `rules(_:)`(Claude의 suggestions를 규칙 문자열로 바꾸는 순수 함수) 하나다. 프로세스·파일·네트워크는 없다. Equatable·Sendable이 아니다(`Any`, closure 때문). AIProjects는 AskUser.swift에서 필드만 읽는다(18곳: tool 7, input 4, call 2, over 2, summary·blockedPath·suggestions 1씩).
  → D1a에서 그대로 AIModels로 내려도 된다("프로세스·네트워크 없음"에 맞음). `over`는 closure 값이지 동작을 가진 객체가 아니다.
- **`NativeVerdict`(Steering.swift 94행): 순수 값.** `enum NativeVerdict: Equatable { case allow, deny(String) }`. AIProjects AskUser.swift가 9곳에서 만든다(deny 7, allow 2).
- **`ToolHome`(Answerer.swift 6~9행): 13곳.** `path` 9, `agyInstalled` 4. AIRuntime 10곳(Answerer 3, CloudModelCatalog 3, CloudModels 2, Usage 2), App 3곳(Login 2, TokenStats 1). 집 폴더 경로와 `~/.local/bin/agy`가 있는지 보는 파일 검사 하나라서 AIModels로 내려도 "네트워크 없음"은 지킨다. 다만 파일 검사라 cloud 쪽(AICloud)에 두는 것도 가능하다. AILocal은 안 쓴다.

## 6. 판단과 다음 단계에 주는 것

- **AIEye: 예비 GO.** C1~C4는 새 public 없이 된다(C4 변형 측정). EyeBench가 쓰는 `EyeCloud.parts`는 사본을 두거나 같이 옮긴다. C5 전에 결정할 것 둘: (1) Settings의 Eye 탭을 AIEye로 옮길지(옮기면 App→Eye 16~24, 안 옮기면 38~46). (2) `SettingsCard`·`SettingsRow`(+ 탭을 옮기면 `SettingsPage`)를 어떻게 할지. AIEye가 내용 뷰만 주고 App이 틀을 씌우는 쪽을 권한다. 공용 UI 모듈은 "Core/Common 금지"에 걸린다.
- **AILocal: 조건부 GO.** D1(값 이동) + `CloudEffort.title` 끊기 + `LocalWeb`의 `Answerer.ask` 주입이 끝나면 common→local 19로 기준 안이다. D0에서 다시 잰다.
- **AICloud: 지금은 NO-GO.** common→cloud 45는 M9 전 모양이다. `askOnce`의 Codex app-server·steering·native session 처리가 Answerer.swift에 있어서 생긴 숫자라, M9 어댑터가 그 부분을 cloud로 가져가면 줄어야 한다. M10 뒤에 D0에서 이 스크립트를 다시 돌린다. 30을 넘으면 THREE_PART_PLAN의 "NO-GO일 때"(파일 이름 접두사로만 정리)를 따른다.
- 이 숫자는 B·C 단계가 시작되기 전 것이다. D0 재측정은 같은 명령으로 하고, 이 문서의 표와 비교한다.

## 7. P0-2 모델 직접 참조 기준값 (2026-12-25, Swift 소스 efcbf93)

이 절은 `python3 -B tools/model_access.py`로 따로 쟀다. G5의 `code_only`로 주석과 문자열을 가린 뒤
`tools/model_access.txt`의 정규식에 일치하는 이름을 출현할 때마다 센다. 한 줄에 두 번 나오면 2건이다.
실행 시 호출 횟수와는 다르다. 파일 수는 참조가 있는 파일 수 / 검사한 Swift 파일 수다.

G5는 문자열 보간 `\(...)` 안의 코드까지 가린다. 예를 들어 AIChat의 `Pictures.swift:73`에 있는
`.codex`와 `Debate.swift:292`의 `.ollama`는 빠진다. 따라서 0건이 되어도 보간 안의 참조는 별도 확인이 필요하다.
`zsh tools/check_modules.sh`의 G8 경고는 같은 측정기로 8개 범위의 합계와 참조가 있는 파일별 건수를
출력한다. 마지막 `G8 total`을 아래 기준값 575건과 비교하면 된다.

| 범위 | 파일 수 | 모델 타입 | provider 상수 | Illuminati 멤버 | 합계 |
|---|---:|---:|---:|---:|---:|
| `app/modules/AIChat` | 25/61 | 188 | 191 | 63 | 442 |
| `app/modules/AIIntegrations/Eye*.swift` | 1/17 | 0 | 1 | 0 | 1 |
| `app/modules/AIProjects` | 2/15 | 0 | 2 | 2 | 4 |
| `app/modules/AIWorkspace` | 1/7 | 2 | 12 | 0 | 14 |
| `app/modules/AIChatRecords` | 1/5 | 2 | 0 | 0 | 2 |
| `app/macos/Eye*.swift` | 2/3 | 89 | 6 | 0 | 95 |
| `app/macos/AssistantApp.swift` | 1/1 | 2 | 11 | 2 | 15 |
| `app/macos/ToolHub.swift` | 1/1 | 0 | 2 | 0 | 2 |
| **합계** | **34/110** | **283** | **225** | **67** | **575** |

## A2 남은 것

A2a에서 G8 기준 provider 상수는 네 파일 합계 65 → 7건이다. AIChat 전체는 191 → 133건,
G8 전체는 575 → 517건이다. 집계에서 빠지는 `Debate.swift` 문자열 보간의 로컬 판정 3곳도 `isLocal`로 바꿨다.

- `Solo.swift` (42 → 2) · `spaceDrawers`는 지정한 그림 계정이 없을 때 Codex만 후보로 쓴다.
  `composeInstruction`의 Claude 전용 “Run commands only to look”은 9/40에서 어댑터의 `promptNotes`로 옮긴다.
  `runSolo`의 YouTube 계정 선택은 `traits.youtube`을 쓰고 Gemini 안내 문구와 도구 설명은 유지했다.
  `spaceDrawers`는 `traits.paints`를 쓴다. A2b에서 `Pictures.swift`와 `Discussion.swift`의 `Pictures.paints`도 이 trait으로 통합했다.
- `Route.swift` (9 → 1) · `RouteJudging.status`의 Gemini 전용 Google 연결 안내를 유지했다.
  `RouteJudge.pick`은 클라우드 provider를 선언 순서(Claude → Codex → Gemini)로 시도한다. 이 순서는 `testRouteJudged`가 검사한다.
- `Debate.swift` (5 → 4) · `Discussion.aiNames`의 네 키는 사용자가 부른 이름과 별칭을 각 provider에 연결한다.
- `Peer.swift` (9 → 0) · `choose`와 `pick`에서 다른 회사를 우선하거나 회사별로 한 명씩 고르는 비교는 유지했다.

### A2b 교체 후

P0-1과 같은 `code_only`와 `tools/model_access.txt`의 provider 식으로 세면 AIChat은
**191 → 133 → 29건**(P0-1 → A2a → A2b)이다. G8 AIChat 전체는 384 → 280건,
8개 범위 합계는 **517 → 413건**(−104)이다. 별도로 M8의 단순 검색
`rg 'provider (==|!=) \.' app -g '*.swift' | wc -l`은 A2b 전후 168 → 112줄이다.

AIChat에 남은 29건 중 7건은 위 A2a 목록과 같다. 나머지 22건은 다음과 같다.

| 파일 | 건수 | 유지한 이유 |
|---|---:|---|
| AIColorWindow | 1 | 색상 편집 창의 초기 선택은 Claude |
| Attachments | 3 | 파일로 이미지를 받는 리더를 바꿀 때 Claude가 참가하면 Claude, 아니면 Codex. Mac·대기열·iPhone이 같은 함수를 쓴다 |
| ChatRecords | 1 | 기본 리더는 Claude. 순서와 참가자 기본값은 선언 순서의 클라우드 전체이며 저장된 목록은 그대로 읽는다 |
| ChatWindow | 5 | 과거 로컬 발화자 이름 복원 1건과 provider별 기본 색 4건 |
| Discussion | 4 | 그림 도구가 있어도 Codex만 항상 쓰고 나머지는 그림 계정 설정을 따른다. 구 모드 참가 스위치 3개는 각각 특정 회사에 대응한다 |
| Pictures | 6 | 별도 지정이 없을 때 Codex 전용 그림 프롬프트와 파일 수집 기본값 2건, 생성 파일 위치와 세션별 수집 처리 4건 |
| SpaceView | 2 | Space 수정 프롬프트와 계정 선택 표시의 Codex 전용 그림 처리 |

`Pictures.rule`의 문자열 보간 안에도 Codex 전용 그림 블록 안내 조건 1건이 있다(집계 외).
회사 간 동등성 비교와 provider별 프롬프트 문구는 유지했다. B7에서 남은 상수를 정리할 때도
`Discussion.paints`의 본인 답변용 정책과 Settings의 그림 계정 지정은 구분해야 한다.

App 대상 네 파일과 Workspace에 남은 상수는 37건이다. 이 중 Workspace만 G8 범위다.

| 파일 | 건수 | 유지한 이유 |
|---|---:|---|
| Settings | 6 | Gemini 중복 추가 방지·전용 추가 절차, 로컬 계정 생성 시 저장할 provider, 회사별 계정 추가 버튼 3개 |
| AISettingsGrid | 1 | Claude in Chrome 지원. 사용자 설정 허용 여부와 별개다 |
| RunConditionsApp | 6 | Codex MCP 비활성화·자격 증명 차단·승인 정책, Gemini 설정 파일의 웹 권한, Claude·Codex의 native 승인 카드. 카드 지원 여부는 세션이나 검색 기능으로 판정하지 않는다 |
| main | 12 | 사용량 판독기 4개, ChatGPT 중복 로그인 경고, 메뉴 막대 약칭 3개와 색 4개 |
| Workspace | 12 | `screenArguments`와 `arguments`의 CLI별 도구 연결·권한 인자 및 로컬 무처리 각 4건, Codex 관리 정책 조회·고정 4건 |

## A6 (9/40) 뒤 AIRuntime

`rg -n 'case \(?\.(claude|codex|gemini)\b' app/modules/AIRuntime` 결과는 `CLIAdapter.swift`의 `CLIAdapters.adapter` 세 줄뿐이다
(ProviderTraits는 AIAccounts, CloudModelCatalog에는 원래 없음). 옮긴 곳:

| 전 | 후 |
|---|---|
| `CloudModels.apply`·`CloudEffort.apply`의 switch | `CLIAdapter.withModel`·`withEffort` (이름·수준 검사는 CloudModels/CloudEffort에 남김) |
| `CloudEffort.levels`·`accepts`·`codexRank`·`codexConfigModel` | `effortLevels`·`takes(effort:)`·`effortOrder`, `CodexCLI.rank`·`configModel` |
| `CloudModels.claudeChoices`·`choices` switch | `ClaudeCLI.models` = `fixedModels`, `choices`는 `traits.catalog`로 |
| `CloudModels.resolved`·`reported`·`session`·`logged` | `ClaudeCLI.resolved`, `outputModel`, `session`, `CodexCLI.logged`·`GeminiCLI.logged` (로그 읽기는 `CLILog`) |
| `CloudPick.best` switch | `quickPick` |
| `EyeCloud.supports` switch | `readsScreen(model:)` |
| `TokenLedger`의 provider별 폴더·needle·switch, `recordApp`의 `(provider, type)` switch | `TokenLog`(TokenUsage.swift의 세 값, 어댑터 `tokenLog`가 고름), `appUsage` |
| Answerer: `stream`의 Claude 확인, seen 모델 catalog, Codex·Gemini의 `.model("")`, session | `streamsText`, `traits.catalog == .fixed`, `reportedModel`이 ""를 돌려줌, `cli.session` |
| Solo `composeInstruction`의 Claude 전용 "Run commands only to look" | `ClaudeCLI.promptNotes`, AIChat은 `CLIPrompt.notes` |

Answerer.swift 줄 수: A3 전 1,053 → A5 뒤 630 → A6 뒤 629. A6에서 Answerer에 남은 provider 분기는 거의 없었고(4곳, 모두 1줄)
대부분은 CloudModels(396 → 235줄)에서 줄었다. G8 409 → 408(Solo 1건).

남은 `provider ==` 비교(case 아님)와 맡을 단계: EyeCloud 5곳(C1·A8: sonnet 고르기, Gemini·로컬 제외 문구, 메뉴 후보),
NativeSessions 4곳(A10 `sessions`: 세션 폴더 구조), Illuminati 2곳(`.ollama` 옛 계정 이전). 실기 확인(5절 A3~A6 열)은 사용자 Mac에서.

## B8 (23/40) 뒤 App 기능 연결·Workspace·Projects·ChatRecords

G8: AIProjects 4 → 0, AIWorkspace 14 → 0, AIChatRecords 2 → 0, AssistantApp 15 → 0, ToolHub 2 → 0 (합계 133 → 96, 남은 건
`app/macos/Eye*.swift` 95와 EyeHands 1). 보간 `\(...)` 안의 직접 참조도 다섯 범위에서 따로 찾았고 없다.

- Workspace.swift의 provider switch 12건은 회사가 아니라 CLI가 규칙을 받는 형식 `ProviderTraits.toolRules`
  (`flags` Claude, `config` Codex, `plugin` agy, `app` 이 Mac)로 고른다. 규칙을 쓰는 코드는 AIWorkspace에 그대로 둔다
  (폴더 규칙과 AutoGuard의 주인. AIRuntime 어댑터로 옮기면 AIRuntime이 AIWorkspace를 알아야 해서 graph가 거꾸로 된다).
- 그대로 두는 값 타입 (36/40 D1에서 AIModels로 내린다):
  - `NativePermission`(AIProjects AskUser.swift 5곳): 필드만 읽는 값 struct. closure `over`가 하나 있지만 질문을 나를 뿐
    동작이 없다(5절). AIProjects는 필드만 읽는다.
  - `NativeVerdict`(AskUser.swift 3곳): `enum { allow, deny(String) }` 순수 값.
  - `LocalAgent.Output`(AIWorkspace 15, ToolHub): 도구 결과 값.
  - `RunConditions`(AssistantApp, ToolHub): 실행 계약 값(D1 목록).
- 그대로 두는 모델 아닌 것: ToolHub의 `LocalWeb.search`·`LocalWeb.fetch`(SearXNG와 HTTP 읽기, 모델 호출 없음).
  AI 검색(`LocalWeb.aiSearch`)만 `ModelHub.webSearch`로 바꿨다.
- `PictureMade`는 AIModels 값이라 AIChatRecords ChatValues.swift가 AIModels에서 바로 쓴다(AIRuntime import 없앰).

## D0 재측정 (35/40, 2026-12-26, HEAD e05d8a0)

결정: NO-GO

AICloud·AILocal 모듈은 만들지 않는다. 근거: common→cloud가 새 public 89개로 기준 30을 넘는다. 그리고 local→cloud 직접 참조가 1개 있다
(`CloudEffort.title`, `Local.swift:684`). 사용자 결정(2026-12-25)에 따라 사용자 승인 없이 이 기준으로 판정했다.

다시 재기: `python3 tools/probes/three_part_measure.py`. 이번에 바꾼 점: M7 묶음을 THREE_PART_PLAN D2·D3·D4의 파일 목록에 맞췄다
(cloud에 `CLIAdapter`·`ClaudeCLI`·`CodexCLI`·`GeminiCLI`·`CloudResolver` 추가, local에 모든 `Local*` 추가, common에 모든
`ModelHub*` 추가). AST를 읽는 모듈에 AIEye를 넣었다. App Eye 파일이 C5에서 AIEye로 옮겨갔기 때문에 3·4절의 Eye 묶음 변형은
건너뛴다. 방법은 위 "방법" 절과 같다. 이름 수는 중첩 타입을 바깥 타입으로 묶어서 셌고, 단어 일치로 찾은 것도 넣었다.
읽은 참조는 40,939개다. 선언 위치가 없어서 묶음을 알 수 없는 참조 439개는 뺐다.

**기능 쪽 전제.** G8(`python3 tools/check_modules.py fast`)은 7개 범위 합계 0이다(AIChat, AIProjects, AIWorkspace,
AIChatRecords, AIEye, AssistantApp, ToolHub 모두 0). P0-2 기준값 575(그때 8개 범위)에서 0이 됐다. C6에서 Eye 범위 둘이 `app/modules/AIEye` 하나로 합쳐졌다. 그래서 아래 숫자는 AIRuntime 안의
결합만 보여준다.

### 묶음별 줄 수

| 묶음 | 파일 | 줄 | P0-1 |
|---|---|---:|---:|
| cloud | CLIAdapter, ClaudeCLI, CloudModelCatalog, CloudModels, CloudPick, CloudResolver, CodexAppServer, CodexCLI, GeminiCLI, NativeSessions, Steering (11) | 2,738 | 1,731 (6) |
| local | EyeEngine, Illuminati, ImageEngine, Local, LocalAgent, LocalAgentTools, LocalGauge, LocalHands, LocalResolver, LocalScreenSession, LocalServer, LocalStorage, LocalTuning, LocalWeb, MLXCluster, ModelSources, PictureSettings, Zstd (18) | 7,796 | 7,728 (17) |
| common | Answerer, Cancellation, ModelHub, ModelHubChat, ModelHubLocal, ModelHubPictures, ModelHubRun, TokenSync, TokenUsage, Usage (10) | 2,698 | 2,325 (5) |
| EyeCloud | EyeCloud (1) | 93 | 504 |

40개 파일이 모두 어느 한 묶음에 들어갔다(어느 묶음에도 없는 파일 0). 합계는 13,325줄이다.

### 방향별 숫자

목표 구조(2.2절)에서는 AIRuntime(common)이 AICloud·AILocal을 import한다. 위→아래 방향에 나오는 internal 이름은 아래 모듈이
새로 public으로 열어야 한다. 아래→위 방향은 import할 수 없으므로 AIModels로 내리거나 주입해야 한다(D1).

| 쓰는 쪽 → 선언된 쪽 | 이름 | internal | public | 새 public (중첩 묶음) | 기준 30 | P0-1 |
|---|---:|---:|---:|---:|---|---:|
| common → cloud (AICloud가 열 이름) | 111 | 80 | 31 | **89** | **초과** | 45 |
| common → local (AILocal이 열 이름) | 111 | 33 | 78 | **30** | 한계와 같음 | 19 |
| cloud → common (AIModels로 내리거나 주입) | 40 | 12 | 28 | 14 | 안 | 3 |
| local → common (같음) | 23 | 3 | 20 | 4 | 안 | 2 |
| **cloud → local** | 0 | 0 | 0 | 0 | 직접 참조 없음 | 0 |
| **local → cloud** | **1** | 0 | 1 | 0 | **직접 참조 1** | 1 |
| EyeCloud → cloud | 11 | 7 | 4 | 9 | | 9 |
| cloud → EyeCloud | 2 | 2 | 0 | 2 | | 0 |
| EyeCloud → common / common → EyeCloud | 1 / 1 | 1 / 0 | 0 / 1 | 1 / 0 | | 7 / 0 |

common→cloud가 45에서 89로 늘었다. M9(CLI 어댑터)가 provider 분기를 `CLIAdapter`와 `ClaudeCLI`·`CodexCLI`·`GeminiCLI`로
옮겼다. 그런데 이 어댑터를 부르는 쪽은 여전히 common의 `Answerer`와 `ModelHub*`이고, 어댑터의 internal 멤버와 `CLICall`·
`CLIPlace` 같은 값 타입을 직접 쓴다. 그래서 provider 지식은 cloud에 모였지만, 창구와 cloud 사이의 접점은 오히려 넓어졌다.
common→local은 M10의 `ModelHub*`가 `LocalResolver`와 `Illuminati` 내부를 직접 써서 19에서 30이 됐다.

### 방향별로 새로 public으로 열어야 할 이름

**common → cloud 89** (쓰는 파일과 이름 수, 겹침 포함: Answerer 69, ModelHub 11, ModelHubChat 15, ModelHubRun 14, TokenUsage 8)
- `CLIAdapter`(타입) 그리고 appServer(_:call:), appUsage(_:into:), arguments, binary, environment, newPictures(_:since:sessions:), place,
  reportedModel(_:events:ran:), result(output:outFile:call:end:), session, streamEvent(_:into:), streamsText, tokenLog,
  unlogged(watched:run:session:): 15
- `CLIAdapters`·`.adapter` 2, `CLIArguments`의 arguments, askedJSON, asks, channel, input, unlogged 6
- `CLICall`(+ `Permissions.init`)·`init(prompt:…)` 2, `CLIEnd`·`init` 2, `CLIPlace`·arguments·directory·init·removed·screenInRun 6,
  `CLIRan`·`init` 2, `CLISetup`·`init` 2, `CLIUsage`·counts·found·init·model·session 6
- `ClaudeCLI`·`wholeAnswer(_:stream:from:to:)` 2, `CloudEffort.apply(_:provider:level:model:)` 1,
  `CloudModelCatalog`(+ `State.generation`·`signingIn`)·`read`·`shared` 3, `CloudModels`의 apply·catalogState·noteSeen 3
- `CloudResolver`·abilities·best·fixed·info·unusable 6, `CodexAppServer`(+ `Plan.arguments`·`cwd`) 1
- `CodexTurn`·answer·close()·endedAt·failure·feed·init·interrupt(wait:)·start()·succeeded 10
- `NativeSessionCall`의 compacted, completed, directory, init(id:resume:directory:system:), nativeID, observe, system 7
- `SteerChannel.attach()`·`detach()` 2, `SteerLink`·channel·closeInput()·cutOff·end·init(channel:input:)·permission·saw·write 9,
  `StreamState`·`init` 2

**common → local 30** (Answerer 37, ModelHub 38, ModelHubChat 16, ModelHubLocal 27, ModelHubPictures 11, ModelHubRun 8, TokenUsage 1)
- `Illuminati`(+ `Need.quick`, `Spec.isPair`·`tools`·`vision`, `StartFailure`·`.memory`), bench(_:now:), isBenched(_:now:),
  measured(_:stats:), movedNote(_:_:_:reason:), quickKinds, resolved, spec(of:), squeezedNote, startFailure, tier, unresolved: 12
- `ImageEngine.draw(_:repo:source:cancellation:progress:steps:)` 1, `LocalChat.encode(system:messages:user:)`·`fitted(_:tier:)` 2,
  `LocalHands.answer(…)` 1, `LocalModel.ask(…)` 1, `LocalServer.ask(…)` 1
- `LocalResolver`·fixed(_:role:ask:)·found·pick·picture·row 6, `LocalThinking.longWait`·`thinks` 2, `MLXCluster.isPushed`·`pushed` 2
- `Zstd`·`Zstd.decode` 2. `Zstd`를 쓰는 곳은 TokenUsage.swift:290(common) 하나뿐이다. 묶음을 잘못 나눈 것이므로 common으로 옮기면
  common→local은 28이다.

**cloud → common 14** (AICloud가 아래로 받아야 할 것): `AgentProgress.init(…)`(ClaudeCLI), `Answerer`(단어), `Answerer.chromeTools`
(ClaudeCLI), `Answerer.tomlString`(CodexAppServer, CodexCLI), `ClaudeUsage.binary`(ClaudeCLI), `RunConditions`(+ `Folders.directory`,
`ScreenTools.arguments`)·`textOnly`, `StreamParser`·`activity(tool:)`, `TokenLedger.claudeLog`·`codexLog`·`geminiLog`, `TokenLog`·`init(…)`.
public 28은 `AIUsage`·`AgentProgress`·`AnswerProgress`·`CodexUsage`·`DebateCancellation`·`GeminiUsage`·`ModelFailure`·
`RunConditions`·`TokenCounts`·`ToolHome`의 멤버다.

**local → common 4**: `AIUsage.init(name:account:)`(Local), `Answerer`(단어), **`Answerer.ask(…)`(LocalWeb.swift:116)**,
`UsageWindow.init(usedPercent:resetsAt:)`(Local, LocalServer). public 20은 `AIUsage`, `AnswerProgress`, `DebateCancellation`의
attach·detach·end·isCancelled, `ModelFailure`, `RunConditions.searchOnly`·`thinkHard`이다.

### cloud ↔ local 직접 호출

- cloud → local: 0.
- local → cloud: 1. `Local.swift:684`의 `LocalThinking.title`이 `default: return CloudEffort.title(level)`로 클라우드 수준 이름을 가져다 쓴다.
- 공통 타입을 거치지만 실제로는 local이 cloud를 부르는 곳: 1. `LocalWeb.aiSearch`(LocalWeb.swift:100~125)가
  `Answerer.ask(account, …, web: true)`로 클라우드 계정에 웹 검색을 맡긴다. 이 함수는 `ModelHub.webSearch`(ModelHubRun.swift:146)를
  통해서만 불린다.

### 판정

| 기준 | AICloud | AILocal |
|---|---|---|
| 방향마다 새 public 30개 이하 | common→cloud **89 (불합격)**, cloud→common 14 | common→local 30(Zstd를 옮기면 28), local→common 4 (합격) |
| cloud↔local 직접 호출 없음 | cloud→local 0 | local→cloud **1 (불합격)**, 그리고 LocalWeb.aiSearch의 클라우드 호출 |
| 결과 | NO-GO | NO-GO |

AILocal만 따로 보면 `CloudEffort.title`을 끊고 `aiSearch`를 창구로 옮긴 뒤에는 기준을 통과할 수 있다. 그래도 지금 숫자로는
불합격이다. 또 30은 기준의 한계값이라 여유가 없다. AILocal만 만들 경우의 이득(T1의 절반)보다 D1a·D1b(AIModels 약속 변경)와
graph 변경의 비용이 더 크다. 그래서 두 모듈 모두 NO-GO로 정한다. 다음 재측정은 E단계 뒤에 같은 명령으로 한다(위 표와 비교).

### LocalAgent·LocalWeb·ToolHome의 자리

- **LocalAgent**(LocalAgent.swift, LocalAgentTools.swift): local 묶음에 그대로 둔다. 이름이 이미 `Local*` 접두사다.
  `LocalAgent.Output`은 도구 결과를 담는 public 값이다. AIWorkspace가 15곳에서 쓰고(LocalShell 생성 7·반환형 5,
  FileBridge 생성 2·반환형 1), App의 ToolHub와 RunConditionsApp도 쓴다. NO-GO라서 D1의 AIModels 이동은 없다. 따라서
  LocalAgent.swift에 그대로 둔다.
- **LocalWeb**(SearXNG 검색, HTTP 읽기, AI 검색): `search`·`fetch`는 모델을 부르지 않는 로컬 도구다. 그래서 local 묶음,
  `LocalWeb.swift`에 둔다. SearXNG를 쓰는 비서 1곳은 App `ToolHub.swift`의 비서 웹 검색이다(`LocalWeb.search` 511행,
  `LocalWeb.fetch` 455·572행). AIAssistant 모듈은 설정 문자열(`AIAssistant.swift:229`의 `webSearch`)만 갖고 AST 참조는 0이다.
  RunConditionsApp의 로컬 모델 web 도구(223·226행)도 같다. 둘 다 G8에 걸리지 않으므로 지금처럼 LocalWeb을 직접 부른다.
  `aiSearch`만 자리가 틀렸다. 이 함수는 클라우드 계정을 부르므로 창구 쪽이다. 본문을 ModelHubRun.swift의 `ModelHub.webSearch`로
  옮기고, 결과 줄을 읽는 `aiResults` 같은 순수 함수만 LocalWeb에 남긴다. 그러면 local→common의 `Answerer.ask`가 없어진다.
- **ToolHome**(지금 Answerer.swift 6~9행): 쓰는 곳은 13곳이다. cloud 7곳(CloudModelCatalog 3, CodexCLI 2, GeminiCLI 2),
  Usage 2곳(쿼터 읽기 `CodexUsage`·`GeminiUsage`, D3가 cloud로 분류한 부분), Answerer 1곳, App 3곳(Login 2, TokenStats 1)이다.
  local은 0곳이다. CLI 도구 집 폴더와 `~/.local/bin/agy` 검사라서 cloud 쪽에 둔다. `CLIAdapter.swift`로 옮기고 public은 그대로
  둔다(App이 쓴다).

### D1 준비: `DebateCancellation.attach`를 부르는 곳

**6곳**으로 P0-1과 같다: Answerer, LocalStorage, MLXCluster(AIRuntime 3), FileBridge, Workspace(AIWorkspace 2), ProjectWork(AIProjects 1).
`SteerChannel.attach()`는 다른 함수라서 세지 않았다. NO-GO라서 D1(취소 토큰을 closure 방식으로 바꿔 AIModels로 내리기)은 하지 않는다.
나중에 다시 GO가 나오면 이 6줄부터 고친다.

### 대체안

대체안: 36~39/40 대신 AIRuntime 안 파일 이름 접두사(Cloud*·Local*·CLI*) 정리 + G8 유지

- 모듈·graph·AIModels 약속은 바꾸지 않는다. 하위 폴더는 쓰지 않는다. `tools/build_modules.sh`는 `app/modules/<M>/*.swift`만
  컴파일하기 때문이다. 바꾸는 것은 파일 이름(`git mv`)과 몇 개의 선언 위치뿐이다. 타입 이름은 그대로라서 파일 이름 바꾸기만으로는
  `docs/api/AIRuntime.txt`와 G8 숫자가 변하지 않는다. 예외는 `LocalWeb.aiSearch`(public, `docs/api/AIRuntime.txt`에 있음)다.
  본문을 `ModelHub.webSearch`로 옮기고 지우면 S1 스냅샷을 갱신해야 하고, MODULES.md에 이유 한 줄을 적어야 한다.
- T2("기능은 창구만")는 graph가 아니라 G8(실패 모드, 합계 0)이 계속 지킨다.

파일 목록 (AIRuntime 40개 → 41개):

| 묶음 | 그대로 | 이름 바꾸기 | 나누기·옮기기 |
|---|---|---|---|
| cloud (`CLI*`·`Cloud*`) | CLIAdapter, CloudModelCatalog, CloudModels, CloudPick, CloudResolver | ClaudeCLI → **CLIClaude**, CodexCLI → **CLICodex**, GeminiCLI → **CLIGemini**, CodexAppServer → **CLICodexAppServer**, NativeSessions → **CLISessions**, Steering → **CLISteering**, EyeCloud → **CloudEye** | Usage.swift의 `CodexUsage`·`ClaudeUsage`·`GeminiUsage`(47행~끝) → 새 **CloudUsage.swift**. `ToolHome`(Answerer.swift 6~9행) → CLIAdapter.swift |
| local (`Local*`) | Local, LocalAgent, LocalAgentTools, LocalGauge, LocalHands, LocalResolver, LocalScreenSession, LocalServer, LocalStorage, LocalTuning, LocalWeb | EyeEngine → **LocalEyeEngine**, Illuminati → **LocalIlluminati**, ImageEngine → **LocalImageEngine**, MLXCluster → **LocalMLXCluster**, ModelSources → **LocalModelSources**, PictureSettings → **LocalPictureSettings** | `LocalWeb.aiSearch` 본문 → ModelHubRun.swift. `Local.swift:684`의 `CloudEffort.title` 대신 로컬 쪽 수준 이름 |
| common (접두사 없음) | Answerer, Cancellation, ModelHub, ModelHubChat, ModelHubLocal, ModelHubPictures, ModelHubRun, TokenSync, TokenUsage, Usage(`UsageWindow`·`AIUsage`만), Zstd | – | Zstd는 TokenUsage만 쓰므로 common이다(D2 목록에서 뺀다) |

EyeCloud는 cloud 묶음의 internal 9개를 쓰고, CodexCLI도 EyeCloud internal 2개를 쓴다. 그래서 cloud 묶음에 넣는다(CloudEye).
이름을 바꿀 때 같이 고칠 곳은 다음과 같다. `tools/probes/three_part_measure.py`에서는 CLOUD·LOCAL 집합(접두사로 바꿔도 된다),
`group()`의 `s == "EyeCloud"` 비교, `misc()`가 읽는 `app/modules/AIRuntime/Steering.swift`(`NativePermission`·`NativeVerdict`)를
고친다. 하나라도 놓치면 스크립트가 FileNotFoundError로 멈추거나 CloudEye를 어느 묶음에도 넣지 못한다. 또 문서와 주석에 나오는
파일 이름도 고친다(`grep -rn "<옛이름>" app tools docs`, 확장자 없이 찾는다). `tools/size_limits.txt`·`tools/test_map.txt`·`module_guard.sha256`에는
AIRuntime 파일 이름이 없다(2026-12-26 확인). 그래서 가드 변경이나 승인이 필요 없다.

(36/40에서 아래 넷을 한 번에 했다. 결과는 다음 절.) 36~39/40 나누기(제안): 36 cloud 이름 바꾸기 + CloudUsage 나누기 + ToolHome 옮기기 / 37 local 이름 바꾸기 /
38 local→cloud 끊기(`CloudEffort.title`, `aiSearch`를 창구로) + 이 스크립트로 cloud↔local 0 확인 / 39 MODULES.md·THREE_PART_PLAN
정리(T1 취소, NO-GO 표). 40(D5 문서·시작 시간)은 모듈이 그대로라서 시작 시간 비교를 하지 않고 문서만 정리한다.

### 대체안 결과 (36/40, 2026-12-26)

D1a(취소 토큰 closure, RunConditions 의존 분리)는 NO-GO라서 하지 않았다. 대신 위 대체안의 36~38 몫과 39 몫의 문서 정리
(MODULES.md AIRuntime 절, THREE_PART_PLAN 상태 줄과 T1 취소)를 이 TODO에서 했다. 36b·37·38/40은 NO-GO 줄만 적고,
39/40은 T1~T8 기계 확인을 한다.

- 이름 바꾸기(`git mv`, 내용 그대로): cloud 7개(CLIClaude, CLICodex, CLIGemini, CLICodexAppServer, CLISessions, CLISteering,
  CloudEye), local 6개(LocalEyeEngine, LocalIlluminati, LocalImageEngine, LocalMLXCluster, LocalModelSources, LocalPictureSettings).
- 나누기·옮기기: Usage.swift의 `CodexUsage`·`ClaudeUsage`·`GeminiUsage`와 그들만 쓰는 `describeLeft`·`parseISODate` → 새
  CloudUsage.swift(Usage.swift에는 `UsageWindow`·`AIUsage`만). `ToolHome` → CLIAdapter.swift. 타입 이름은 그대로다.
- local→cloud 끊기: `LocalThinking.title`이 `CloudEffort.title` 대신 자기 단계(low·medium·high) 이름을 갖는다(같은 글자).
  `LocalWeb.aiSearch` 본문은 유일한 호출부였던 `ModelHub.webSearch`로 옮겼다. 결과를 읽는 `LocalWeb.aiResults`는 그대로 LocalWeb에 있다.
  public 이름 1개가 빠졌다(`LocalWeb.aiSearch`, docs/api/AIRuntime.txt). `limit`(늘 8)과 `cancellation`(늘 nil)
  인자는 부르는 곳이 쓰지 않아서 상수로 바꿨다.
- `tools/probes/three_part_measure.py`는 이제 접두사로 묶는다(`CLI*`·`Cloud*` cloud, `Local*` local, 나머지 common, Zstd는 common).

같은 명령의 결과(AIRuntime 41개 파일, 어느 묶음에도 없는 파일 0):

| 묶음 | 파일 | 줄 |
|---|---:|---:|
| cloud (`CLI*`·`Cloud*`) | 13 | 3,329 |
| local (`Local*`) | 17 | 7,376 |
| common | 11 | 2,622 |

| 쓰는 쪽 → 선언된 쪽 | 이름 | internal | public | internal, 중첩 묶음 | D0 |
|---|---:|---:|---:|---:|---:|
| cloud → local | 0 | 0 | 0 | 0 | 0 |
| **local → cloud** | **0** | 0 | 0 | 0 | 1 |
| cloud → common | 49 | 16 | 33 | 18 | 14 (EyeCloud 따로) |
| local → common | 21 | 2 | 19 | 3 | 4 |
| common → cloud | 114 | 80 | 34 | 89 | 89 |
| common → local | 112 | 34 | 78 | 30 | 30 |

cloud↔local 직접 참조는 이제 양쪽 0이다. local→common에서 `Answerer.ask`가 빠졌다(남은 것: `AIUsage.init`, `UsageWindow.init`,
단어 `Answerer`). common→local은 Zstd가 common으로 와서 2개 줄었지만 `ModelHub.webSearch`가 `LocalWeb.flat`·`aiResults`를 써서
2개 늘어 30 그대로다. cloud→common이 14에서 18로 는 것은 묶음이 바뀌어서다: 쿼터 읽기(CloudUsage)가 cloud로 와서
`AIUsage.init`·`UsageWindow.init`·`UsageWindow.usedPercent`·`Answerer.chatDir` 4개가 더해지고(`ClaudeUsage.binary`는 cloud 안이 되어 빠짐),
CloudEye의 `ModelHub.unusable` 1개가 더해졌다. 이 분리를 지키는 가드는 없다(새 가드는 승인 필요). 다시 잴 때는 이 스크립트로
cloud↔local 0을 확인한다.

## 최종 (39/40, 2026-12-26, HEAD 1d3ae28)

D0 재측정 "결정: NO-GO"라서 graph는 바꾸지 않았다. `tools/module_graph.txt`·각 모듈 `dependencies`·`tools/module_guard.sha256`은
그대로다. AICloud·AILocal 모듈은 없고, 어느 `module_graph.txt` 줄·`dependencies`·`import`에도 그 이름이 없다. 2.2절의 최종 graph(AICloud·AILocal 줄)는
GO일 때의 모양이라 적용하지 않는다. `docs/api/AIRuntime.txt`(S1)에 `AICloud`·`AILocal` 0개라 ModelHub public 선언도 그대로 둔다.
G8(`tools/model_access.txt`, 21줄 모두 `fail`)은 남긴다.

NO-GO 기준: T1은 모듈 분리 항목이라 취소됐고(대체안으로 확인), 나머지는 모듈 분리와 관계없어 그대로 확인했다.

| # | 확인 명령 | 결과 | 판정 |
|---|---|---|---|
| T1 (취소, 대체안) | `python3 tools/probes/three_part_measure.py` M7 | cloud 13·local 17·common 11파일, 어느 묶음에도 없는 파일 0. cloud→local 0, local→cloud 0 | 참 (대체안) |
| T2 | NO-GO일 때 규정대로 G8이 지킨다: `python3 tools/check_modules.py fast`(G8, `tools/model_access.txt` 21줄 모두 `fail`). 보조로 G1(`python3 tools/check_module_dependencies.py`)과 `grep -E '\b(AICloud\|AILocal)\b'` graph·dependencies·`import` | G8 7개 범위 합계 0(실패 모드라 하나라도 생기면 check_modules 실패). G1 PASS, ②(AIChat·AIChatRecords·AIProjects·AIWorkspace·AISpaces·AIAssistant·AIRemote·AIIntegrations)·③(AIEye) 줄의 ① 이름은 AIRuntime(`*` 포함)·AIModels뿐, AICloud·AILocal 0. 분리 모듈이 없어서 G1만으로는 창구 우회를 못 잡는다 | 참 |
| T3 | G1 + graph 줄 읽기 + 각 모듈 `import` 모으기 | ② 줄 어디에도 AIEye 없음. AIEye 줄·import = AIAccounts AILocalization AIModels AIRuntime(② 없음) | 참 |
| T4 | `python3 tools/check_modules.py fast`(G8 provider 상수 줄) | 7개 범위 합계 0 | 참 |
| T5 | 같은 G8(`CloudPick`·`EyeCloud`·`ImageEngine`·`PictureSettings`·`EyeEngine`) | 0 | 참 |
| T6 | 같은 G8(`CloudModels`·`Illuminati.`·`LocalModel`·`MLXCluster`·`LocalChat`·`LocalGauge`·`LocalWatch`·`LocalStats`·`LocalHands`) | 0 (G8 total 0) | 참 |
| T7 | `app/modules/AIRuntime/boundary`, `Answerer.swift:64`, `docs/api/AIRuntime.txt` | boundary 첫 줄 `_ = Answerer.self` · `Answerer` · `hidden`, 선언 `enum Answerer`(internal), S1에 `Answerer` 0. S1·S2·S3는 run_mode2 stage 2(`check_modules.sh slow`)에서 PASS | 참 |
| T8 | `zsh tools/tests/run_mode2.sh` 전체, `zsh tools/build_app.sh --stage` | 아래 "공통 완료 기준 결과". 이 TODO는 문서만 바꿔서 동작 변화 0 | 자동 확인 참. 5절 D열 실기 확인은 하지 않음(실기 미확인) |

G8 범위: AIChat, AIProjects, AIWorkspace, AIChatRecords, AIEye, `app/macos/AssistantApp.swift`, `app/macos/ToolHub.swift`. AIAssistant·AIIntegrations
모듈은 graph에서 AIRuntime을 `*`(public 인터페이스가 이름을 쓸 때만)로만 가지고 import가 없어서 G1이 막는다.

### 공통 완료 기준 결과 (2026-12-26, 문서 변경만 있는 작업 트리, HEAD 1d3ae28)

- `zsh tools/build_app.sh --stage`: 통과(Candidate ready: AI Illuminati.update.app).
- `zsh tools/check_modules.sh`(fast): G1 PASS, G2-G8·S3 PASS, G8 total 0.
- `zsh tools/tests/run_mode2.sh` 전체: rc 0, 12단계 통과, 앱 테스트 158개 실패 0(runs.jsonl `failed_tests` 빈 목록, 392 s).
  stage 2의 `check_modules.sh slow`: "PASS: public API snapshots, boundary files, sizes (App 20338 lines)"(S1·S2·S3, size guard).
- 실기 확인(5절 D열): 하지 않았다. 코드가 바뀌지 않아서 36/40 뒤의 상태와 같다.
