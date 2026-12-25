# AIModels 창구(모델 허브) 업데이트 계획 (2026-12-24, HEAD 43c7612)

> 2026-12-25: 전체 순서와 M10 위치(ModelHub는 AIRuntime), M12 모양(AIRunCore 대신 AIModels)은 `docs/THREE_PART_PLAN.md`가 대신한다. M8·M9 절은 그대로 쓴다.

상태: `docs/THREE_PART_PLAN.md`의 TODO로 진행. 이 문서는 M8·M9 상세(바꿀 줄, 인자 비교 테스트)를 위해 남긴다.
근거: 코드 직접 읽음 (AIModels 2파일, AIRuntime Cloud*/Local*/Answerer/ModelSources, Route.swift, CloudEye.swift, EyeApp.swift, ModelsRoles.swift). 숫자는 `rg`로 셈.

---

## 0. 목표와 하지 않는 것

**목표 (끝났을 때 참이어야 하는 것)**
1. 기능(Chat의 RouteJudge, Eye, 그림, 음원)은 "이 용도(role)에 맞는 모델"을 `AIModels` 한 곳에 묻는다. `CloudPick.best`나 `EyeEngine.model`을 기능이 직접 부르지 않는다.
2. 클라우드 모델도 로컬 모델처럼 같은 목록·같은 role·같은 models.json에 들어간다. 모델 창에서 같이 보인다.
3. provider별 차이는 **trait 표 한 곳 + CLI 어댑터 파일 하나**에 있다. 지금처럼 `provider == .x`가 여러 파일에 흩어지지 않는다.
4. (조건부) 측정이 GO면 `AICloud` / `AILocal` 모듈로 나뉜다.

**하지 않는 것**
- 별도 앱·데몬 만들기 (조건 생기면 마지막 M13).
- `Account.Provider` raw value 변경 (`"ollama"` 그대로, 저장된 계정 목록이 읽혀야 함).
- 기존 UserDefaults 키 삭제 (`eyeBrain`, `eyeModel`, `pictureModel` 등: 옛 앱이 같은 Mac에서 읽음. 지금 `ModelStore.migrate` 방식 유지).
- 사용자에게 보이는 동작 변경. M7~M10은 **동작이 같아야 통과**다. 화면이 바뀌는 건 M11뿐.

---

## 1. 지금 상태 (직접 확인)

| 항목 | 지금 |
|---|---|
| AIModels | 296줄. 로컬 모델만. `ModelRecord.Engine` = ollama/mlx/eye/image/server/venv/system/audio. role 4개(`eye.pointer`, `image.draw`, `image.edit`, `music.gen`). `ModelStore.register(name, read)`로 AIRuntime가 디스크 소스를 등록 (`ModelSources.registerAll`). |
| 클라우드 모델 선택 | `CloudModels`(계정별 고른 모델, UserDefaults), `CloudModelCatalog`(CLI에서 목록 읽기), `CloudPick.best`(작은 모델 자동 선택), `EyeCloud.pick/mid`(Eye 빠름/정확). 전부 AIRuntime, models.json과 무관. |
| 같은 일을 하는 곳이 여럿 | "가장 여유 있는 계정 + 작은 모델" 고르기가 `CloudPick.best`(Route, Eye 빠름)와 `EyeCloud.mid`(Eye 정확)에 따로 있음. Eye 선택값은 `EyeModelChoice`(App, `eyeBrain` 키, `"auto"|"accurate"|"cloud:<id>|<model>"|"local"`)라는 자기 형식. |
| provider 분기 | `case .claude/.codex/.gemini/.ollama` 70곳 / 17파일, `provider ==`·`!=` 215곳. 가장 많은 곳: Answerer.swift(case 7 + 비교 35), CloudModels.swift(14 + 12), Solo.swift(비교 14), Settings.swift(10), TokenUsage.swift(2 + 9), Workspace.swift(8 + 4), main.swift(8 + 3). |
| Answerer | 1,053줄. `askOnce`(382행~)가 provider별로 binary·arguments를 만들고(425~469행), 결과 파싱(700~748행)과 스트림 처리(`handle`, 992~1050행)도 provider별 switch. |
| cloud↔local 결합 (대충 셈) | AIRuntime 안에서 이름 기준: cloud→local 실제 참조는 거의 `EyeCloud`→`EyeEngine.Answer`(30). local→cloud는 `AIUsage`/`UsageWindow`/`CloudEffort`/`Pick`(약 13). 공통(Answerer)→양쪽. `Failure`/`Entry`/`Result`는 중첩 타입 이름이 겹친 noise라 정식 측정 필요. **첫인상은 GO 가능성 있음, 확정 아님.** |

---

## 2. 바뀐 뒤 모양

```
기능 (AIChat RouteJudge · Eye · Pictures · 음원)
        │  ModelHub.pick(role, ask)     ← 기능은 이것만 부름
        ▼
AIModels (data + 규칙, 프로세스/네트워크 없음)
   ModelRole(용도·허용 종류·자동 정책) · ModelChoice(저장값) · models.json
   ModelHub: resolver 등록소 (지금 ModelStore.register와 같은 방식)
        ▲ register(.cloud, resolver)        ▲ register(.local, resolver) / register(source)
        │                                    │
 AICloud (또는 AIRuntime/Cloud)        AILocal (또는 AIRuntime/Local)
   ProviderTraits 사용                    Ollama · MLX · Eye · 그림 · 음원
   CLI 어댑터 Claude/Codex/Gemini         ModelSources (디스크 읽기)
   카탈로그 · 작은 모델 규칙 · 쿼터 읽기     (M13: supervisor)
        └──────────── Answerer (공통 실행 흐름) ───────┘
```

의존 방향은 지금과 같다: AIModels는 AIRuntime를 모른다. AIRuntime가 앱 시작 때 resolver를 **등록**한다 (이미 `ModelSources.registerAll`이 쓰는 방식).

---

## 3. 단계별 계획

순서: **M7 측정 → M8 trait 표 → M9 CLI 어댑터 → M10 ModelHub/role → M11 모델 창 클라우드 → M12 모듈 분리(GO일 때만) → M13 supervisor(조건부)**.
M8·M9는 M7 결과와 상관없이 가치가 있다. M10은 M8 뒤면 된다(M9와 병렬 가능).

### M7. 측정 (코드 변경 없음, 문서만)

- **하는 일:** `docs/aichat-split-measure.md`에 쓴 S2 방식 그대로, AIRuntime 파일을 cloud / local / common 세 묶음으로 나누고 묶음 사이에 internal 이름이 몇 개 오가는지 센다. 중첩 타입(`Failure`, `Entry`)은 바깥 타입으로 묶어서 센다.
  - cloud: CloudModels, CloudModelCatalog, CloudPick, CodexAppServer, NativeSessions, Steering
  - local: Local*, MLXCluster, ImageEngine, EyeEngine, EyeCheck, PictureSettings, ModelSources, Illuminati, Zstd
  - common: Answerer, Cancellation, Usage, TokenUsage, TokenSync
  - **EyeCloud는 따로 본다.** Eye의 프롬프트·응답 규칙이라 AIIntegrations(Eye 쪽)로 옮기는 게 맞는지 같이 판단.
- **산출물:** `docs/three-part-measure.md`(2026-12-25, THREE_PART_PLAN P0-1과 같이 잼. 처음 이름은 `aimodels-split-measure.md`) — 묶음별 줄 수, 방향별 public으로 열어야 하는 이름 목록, GO/NO-GO, common에서 떼야 할 타입 목록(`Failure`, `DebateCancellation`, `AnswerProgress`, `RunConditions`, `ToolHome` 후보).
- **GO 기준(제안):** 방향마다 새로 public으로 여는 이름 30개 이하, 그리고 cloud↔local이 서로를 직접 부르지 않음(공통 타입 경유만). AIChat 측정 때 46~235개가 NO-GO였던 것과 비교 가능하게.
- **완료 확인:** 문서에 숫자와 이름 목록이 있고, 측정 스크립트가 같은 HEAD에서 다시 돌리면 같은 숫자.
- TODO 1개.

### M8. Provider trait 표 (AIAccounts)

- **왜:** 215곳 비교의 상당수는 "이 provider가 X를 할 수 있나"라는 **같은 질문의 반복**이다. 예: `![.claude, .codex].contains(provider)` = 검색만 가능한가(Answerer 423행), `provider != .gemini` = 스트림하나(471행), `provider == .ollama` = 로컬인가(수십 곳), `[.claude, .codex].contains(account.provider) && !isSchool` = 화면 보낼 수 있나(EyeCloud 31행).
- **추가:** `app/modules/AIAccounts/ProviderTraits.swift` (새 파일, 데이터만)
  ```swift
  public struct ProviderTraits {
      public enum Kind { case cloud, local }
      public enum Pictures { case inline, files, none }   // Codex·Claude inline, Gemini 파일 복사
      public let kind: Kind
      public let streams: Bool              // Gemini false
      public let searchOnly: Bool           // WebSearch만(페이지 안 읽기) 가능: Claude, Codex
      public let pictures: Pictures
      public let effort: Bool               // effort 단계 있음
      public let resumableSession: Bool
      public let noTranscriptFlag: Bool     // --no-session-persistence / --ephemeral (Eye가 요구)
      public let userSettings: Bool         // ~/.claude hooks 등 (AICapabilities.userSettings)
      public let catalog: CatalogSource     // .fixed(Claude) / .appServer(Codex) / .list(Gemini) / .disk(local)
      public let maxPromptBytes: Int?       // Gemini 180000
  }
  extension Account.Provider { public var traits: ProviderTraits { switch self { ... } } }  // switch는 여기 하나
  ```
- **바꾸는 곳 (기계적, trait 질문인 것만):**
  - Answerer.swift: 400(maxPromptBytes), 405(pictures == .files), 423(searchOnly), 471(streams), 393/163/240/256(kind == .local)
  - CloudEye.swift 31: `traits.noTranscriptFlag && traits.pictures == .inline && !account.isSchool && AICapabilities.rule(account, .screen) != .off`. 학교 계정 제외와 화면 권한 조건은 그대로 두고, 학교 계정·화면 off 계정이 false인 회귀 테스트를 둔다
  - AICapabilities.swift 22/28: `traits.userSettings`
  - Solo.swift 14곳, Settings.swift 10곳, AISettingsGrid 6곳, RunConditionsApp 6곳 중 kind/streams 질문인 것
  - `provider == .ollama` → `provider.traits.kind == .local` 또는 `account.isLocal` 편의 속성
- **그대로 두는 곳:** 실제 CLI 인자·파싱이 다른 곳(M9에서 어댑터로), 화면 문구(`title`).
- **완료 확인:** 빌드, 전체 테스트(`tools/tests`) 통과, `rg "provider == \.|provider != \."` 수가 줄어든 것 기록(목표: 215 → 100 이하, 남은 건 M9 대상). 동작 변화 0 (test diff 없음).
- **위험:** 낮음. 실수하면 한 provider만 기능이 꺼지는 종류 → 테스트의 provider별 경로가 잡아줌. Gemini 경로(그림 파일 복사, 스트림 없음)는 테스트가 얇으니 수동으로 Gemini 답 1번 확인.
- TODO 2개 (AIRuntime 쪽 / AIChat·App 쪽).

### M9. CLI 어댑터 (AIRuntime 안에서 파일 분리)

- **왜:** Answerer의 provider switch 세 덩어리(인자 425~469, 결과 700~748, 스트림 992~1050)와 CloudModels의 `apply`/`reported`/`session`/`logged` switch가 같은 provider 지식을 네 군데 나눠 갖고 있다.
- **추가:** `app/modules/AIRuntime/CLIAdapter.swift` (protocol, internal) + `CLIClaude.swift`, `CLICodex.swift`, `CLIGemini.swift`
  ```swift
  protocol CLIAdapter {
      var binary: String? { get }
      func arguments(_ call: CLICall) -> [String]                // askOnce 425~469 + 471~548의 provider별 수정
      func environment(_ call: CLICall) -> [String: String]      // 569~576 (Claude env)
      func result(output: String, outFile: String, call: CLICall) -> String?   // 700~748
      func streamEvent(_ json: [String: Any], into state: inout StreamState)   // handle(_:) 992~1050
      func reportedModel(_ output: String, events: Bool) -> String?            // CloudModels.reported/session/logged
  }
  struct CLICall { prompt, images, web, searchOnly, session, run, model, effort, timeout, chatDir, permissions… }
  extension Account.Provider { var cli: CLIAdapter? }   // .ollama → nil (LocalModel/LocalServer 경로 그대로)
  ```
- **Answerer에 남는 것:** 취소 확인, 시간 제한, 프로세스 실행, steering, 진행 보고, Codex app-server 분기 호출(`CodexAppServer.plan`은 CodexCLI 안에서 판단만 하고 실행은 Answerer). Answerer 1,053 → 약 600줄 예상(추정).
- **CloudModels.swift:** `apply(_:provider:model:)`, `CloudEffort.apply` → 어댑터 메서드로. 계정별 선택값 저장(`model`, `set`, `choices`)은 그대로 (M10에서 role과 연결).
- **이동 규칙:** 한 TODO에 provider 하나. 코드는 **잘라 붙이기만**, 로직 수정 금지. 각 TODO 끝에 전후 인자 배열이 같다는 테스트를 하나 둔다(같은 `CLICall`로 옛 경로/새 경로 인자 비교 → 옮긴 뒤 옛 경로 삭제).
- **완료 확인:** 빌드, 전체 테스트, 실제 앱에서 Claude·ChatGPT·Gemini 각각 Solo 답 1번 + 세션 이어 답 1번 + 그림 첨부 1번, Claude steering 1번. size guard 통과.
- **위험:** 중간. 채팅 실행 핵심. 인자 순서(`--search`는 `exec` 앞, Claude `-p` 제거 537행)가 깨지기 쉬움 → 위 인자 비교 테스트로 막음.
- TODO 4개 (protocol + Claude / Codex / Gemini / CloudModels 정리·옛 코드 삭제).

### M10. ModelHub: 클라우드까지 role로 (AIModels 확장)

- **왜:** "작은 모델 하나 골라 줘"가 Route와 Eye에서 따로 구현되고, Eye 선택값은 자기 형식이다. 이걸 AIModels의 role 하나로 모은다.
- **AIModels에 추가 (`app/modules/AIModels/ModelHub.swift`, 새 파일, 데이터·규칙만):**
  ```swift
  /// role을 채우는 모델: 로컬 레코드 또는 클라우드 계정+모델.
  public enum ModelRef: Codable, Hashable {
      case local(recordID: String)                          // "eye:mlx-community/…"
      case cloud(accountID: String, model: String?, effort: String?)
  }
  /// 사용자가 role에 저장한 값. auto는 정책 이름.
  public enum ModelChoice: Codable, Hashable { case auto(String), fixed(ModelRef), localOnly }
  public struct ModelAsk {                                   // 기능이 매번 넘기는 조건
      public var allowed: (Account) -> Bool                  // 회사 잠금, 화면 권한, 동의 — 판단은 기능 몫(지금과 같음)
      public var online: Bool
  }
  public struct ModelPick { public let ref: ModelRef; public let why: String? }   // why: "고른 모델 못 씀(쿼터)" 등
  public enum ModelHub {
      public static func register(_ kind: Kind, _ resolve: @escaping (ModelRole, ModelChoice, ModelAsk) -> ModelPick?)
      public static func pick(_ role: ModelRole, _ ask: ModelAsk) -> ModelPick?   // 저장값 → resolver 순서(cloud → local)
      public static func choice(_ role: ModelRole) -> ModelChoice
      public static func set(_ role: ModelRole, _ choice: ModelChoice)
  }
  ```
- **ModelRole 확장:** `kinds: Set<Kind>`(cloud/local 허용)와 `autoPolicies: [String]` 추가. 새 role:
  - `chat.judge` — 지금 `RouteJudge.pick`(Route.swift 386~396): auto "small" = Claude haiku → ChatGPT 소형 → Gemini(구글 닿을 때) → 답하는 로컬이 large면 그것.
  - `eye.step` — 지금 `EyeModelChoice` + `EyeCloud.pick/mid`: auto "fast"(haiku → ChatGPT 소형 → 로컬), auto "accurate"(sonnet → Terra/Sol → 로컬), fixed cloud, localOnly.
  - 기존 `eye.pointer`(로컬 Eye 모델)는 그대로. `eye.step`이 local로 떨어질 때 `eye.pointer`의 모델을 씀.
- **models.json:** `ModelChoices.roles`는 `[String: String]`(role → model id). 호환 유지를 위해 값 형식을 확장한다: 기존 `"eye:<repo>"` 그대로 = `.fixed(.local)`, 새로 `"auto:fast"`, `"cloud:<accountID>|<model>"`, `"local"`. 디코더는 모르는 값이면 role 기본값. 새 필드 추가 없음 → 옛 앱이 새 파일을 읽어도 role 하나가 "모르는 id"로 보일 뿐 깨지지 않음 (지금 `init(from:)`이 모든 필드 optional이라 안전, M10 TODO에서 옛 앱 형식 디코딩 테스트로 확인).
- **AIRuntime 쪽:** `CloudPick.best` + `EyeCloud.mid`를 `CloudResolver`(새 파일 `app/modules/AIRuntime/CloudResolver.swift`) 하나로: 정책 표(`"small"`: [(.claude,"haiku"), (.codex, smallModel), (.gemini, smallModel, googleOnly)], `"accurate"`: [(.claude,"sonnet"), (.codex, midModel)])를 데이터로 두고 같은 "가장 여유 있는 계정" 루프 하나로 처리. `LocalResolver`는 role의 local 기본값(`eye.pointer` 모델, 답하는 large 로컬). `ModelSources.registerAll()`에서 둘 다 등록.
- **기능 쪽 교체:**
  - Route.swift 386~396 `RouteJudge.pick` → `ModelHub.pick(.chatJudge, ask)` 결과를 `RouteJudge`로 변환. 테스트 `testRouteJudged`(tools/tests/project_work.swift:937) 그대로 통과해야 함.
  - CloudEye.swift `pick`/`mid` → 삭제하고 `ModelHub.pick(.eyeStep, ask)`. `allowed`(31행)는 `ModelAsk.allowed`로 Eye가 넘김.
  - EyeApp.swift 116~145 `EyeModelChoice` → `ModelChoice`로 대체. `eyeBrain` 값은 `ModelStore.migrate`와 같은 방식으로 `eye.step` role에 한 번 옮기고 키는 남김. 동의(`eyeCloudConsent`, EyeModelSettings.swift 16)는 role이 아니라 기능 몫이니 그대로, `ask.allowed`에 포함.
  - EyeApp.swift 339의 직접 고르기(`"sonnet" : "haiku"`, `midModel`)도 resolver 경유.
- **CloudModels(계정별 채팅 모델)는 이번엔 role로 안 옮김.** 계정 하나 = 채팅 참여자 하나이고 계정마다 "이 계정이 쓸 모델"이라 role(용도)과 성격이 다름. 모델 창에서 같이 보여주기만(M11).
- **완료 확인:** 빌드, `testRouteJudged`·`testEyeCloud`·`testEyeCloudCLI`·`testCloudModels`·`testModelSources` 포함 전체 통과, 새 테스트: ① 옛 `eyeBrain` 4종 값 → 같은 `ModelPick` ② 옛 models.json(roles만 eye:/image:) 그대로 읽힘 ③ 고른 클라우드 모델이 쿼터 0이면 다른 계정으로 안 넘어가고 `why`와 함께 nil (43c7612 동작 유지) ④ 오프라인이면 local. 실제 앱에서 Eye 빠름/정확/고정/로컬 네 가지 1번씩, 채팅 판정 1번.
- **위험:** 중간. Eye의 "고른 모델이 안 되면 다른 데로 안 보냄" 규칙(43c7612)과 Enterprise 계정 제외가 깨지면 개인정보 문제 → 위 ③과 `allowed` 테스트 필수.
- TODO 4개 (ModelHub·ModelRef·저장 형식 / CloudResolver·LocalResolver / Route 교체 / Eye 교체·eyeBrain 이전).

### M11. 모델 창에 클라우드 (App)

- **바꾸는 곳:** `app/macos/ModelsRoles.swift`(role 행에 cloud 선택지·auto 정책 표시), `app/macos/ModelsEngines.swift` 또는 새 `app/macos/ModelsCloud.swift`(계정별 카탈로그: `CloudModels.choices(account)`, `catalogStatus`, 새로고침 버튼, 각 모델의 "사용처" = 그 모델을 가리키는 role + 그 계정의 채팅 모델).
- **규칙:** 클라우드 모델은 삭제 버튼 없음(`removable` false와 같은 취급). Enterprise 계정은 Eye role 후보에 회색 + 이유.
- **Settings › Eye › 모델 메뉴**와 모델 창의 `eye.step` 행은 같은 `ModelHub.choice/set`을 씀 → 한 쪽에서 바꾸면 다른 쪽도 바뀜.
- **완료 확인:** 빌드, UI는 `ui-mockup-from-code`로 시안 먼저 보여주고 승인 후 구현. 실제 창에서 role 바꾸기 → Eye 패널 두 번째 줄 문구가 같은지.
- **위험:** 낮음(화면). 단 사용자에게 보이는 변화라 시안 승인 필요.
- TODO 2개 (시안 / 구현).

### M12. AICloud / AILocal 모듈 분리 (M7이 GO일 때만, 승인 필요)

- **전제:** M8~M10이 끝나 provider 지식이 어댑터·trait·resolver에 모여 있어야 함. 그래야 측정 숫자가 작아짐. **M10 뒤에 M7 측정을 한 번 더** 하고 판단.
- **모양 (GO일 때):**
  ```
  AIModels  → AIAccounts, AILocalization
  AIRunCore → AIAccounts, AILocalization            (새: Failure, DebateCancellation, AnswerProgress, RunConditions, ToolHome)
  AICloud   → AIRunCore, AIModels, AIAccounts       (CLI 어댑터, CloudModels, CloudModelCatalog, CloudResolver, CodexAppServer, NativeSessions, Steering)
  AILocal   → AIRunCore, AIModels, AIAccounts       (Local*, MLXCluster, ImageEngine, EyeEngine, ModelSources, LocalResolver, Illuminati)
  AIRuntime → AICloud, AILocal, AIRunCore, AIModels (Answerer, Usage, TokenUsage, TokenSync: 쿼터는 클라우드·Illuminati 공통이라 위에 둠)
  ```
  기능 모듈은 지금처럼 AIRuntime만 import → 기능 쪽 import 변경 최소. G1 규칙(AIRuntime import하는 모듈은 의존 인터페이스 선언)에 AICloud*/AILocal*/AIRunCore* 추가.
- **EyeCloud:** M7에서 Eye 쪽이 맞다고 나오면 AIIntegrations로 이동(EyeBrain 옆). `EyeEngine.Answer` 형식은 AILocal public.
- **바꾸는 곳:** `app/modules/<새 모듈>/dependencies`, `boundary`, 빌드 스크립트의 모듈 목록(`Build AI Illuminati.command`/tools 쪽, 기존 모듈 추가 커밋 따라함), `docs/MODULES.md` 표·그래프, `docs/api/*.txt`.
- **완료 확인:** 빌드, 전체 테스트, boundary check, size guard, 앱 시작 시간(PERF_BASELINE.md 방식) 악화 없음, 실제 앱에서 클라우드 답·로컬 답·Eye·그림 각 1번.
- **NO-GO일 때:** 모듈은 안 만들고 AIRuntime 안에 `Cloud/`, `Local/` 하위 폴더로만 정리(파일 이동, 같은 모듈). M8~M11의 이득은 그대로.
- TODO 3~5개 (AIRunCore / AILocal / AICloud / 문서·경계). 정확한 분할은 측정 결과로.

### M13. 로컬 엔진 supervisor (조건부, 지금 계획 대상 아님)

- 계기: 음원 엔진을 붙일 때, 또는 Eye helper(H probe 결과)가 같은 로컬 모델을 써야 할 때.
- 내용만 메모: pairBlock lock, Python 엔진 서버(이미지·Eye·음원) 띄우기/내리기/메모리 예산을 `AILocal/EngineSupervisor` 하나로. 프로세스 사이 공유가 필요해지면 그때 XPC/LaunchAgent. 별도 계획 문서로.

---

## 4. TODO 분할 (약 30분 단위, 순서)

| # | TODO | 의존 | 승인 |
|---|---|---|---|
| 1 | M7 측정 문서 | – | 불필요(문서) |
| 2 | M8a ProviderTraits 추가 + AIRuntime 교체 | – | – |
| 3 | M8b AIChat·App의 trait 질문 교체 | 2 | – |
| 4 | M9a CLIAdapter protocol + ClaudeCLI (인자 비교 테스트) | 2 | – |
| 5 | M9b CodexCLI | 4 | – |
| 6 | M9c GeminiCLI | 4 | – |
| 7 | M9d CloudModels apply/reported 정리, 옛 switch 삭제 | 5,6 | – |
| 8 | M10a ModelHub·ModelRef·ModelChoice + 저장 형식 호환 테스트 | 2 | – |
| 9 | M10b CloudResolver·LocalResolver (CloudPick·EyeCloud.mid 합침) | 8 | – |
| 10 | M10c Route의 RouteJudge.pick 교체 | 9 | – |
| 11 | M10d Eye 교체 + eyeBrain 이전 | 9 | – |
| 12 | M11a 모델 창 클라우드 시안 | 11 | **시안 승인** |
| 13 | M11b 구현 | 12 | – |
| 14 | M7 재측정 → M12 GO/NO-GO | 7,11 | **모듈 추가 승인** |
| 15+ | M12 (GO면 3~5개, NO-GO면 폴더 정리 1개) | 14 | – |

각 TODO 공통 완료 기준: 빌드, `tools/tests` 전체, boundary check, size guard, `docs/MODULES.md`·`docs/api` 갱신(public 이름이 바뀐 경우), commit·push.
각 TODO detail에 쓸 것: 위 해당 절의 "바꾸는 곳 / 그대로 두는 곳 / 완료 확인" 그대로.

---

## 5. 확인 안 한 것 / 가정

- cloud↔local 결합 숫자는 이름 grep 대충 셈. 정식 측정(M7) 전까지 GO 가능성은 추측.
- `provider ==` 215곳 중 trait 질문 비율("100 이하로 줄어듦")은 추정. 일부는 화면 분기라 남음.
- Answerer 600줄 예상은 추정.
- Workspace.swift(case 8)와 main.swift(case 8)의 분기는 자세히 안 읽음. M8b TODO에서 trait인지 어댑터인지 분류.
- models.json 값 형식 확장 시 **옛 앱**이 `"auto:fast"`를 만나면 해당 role을 "없는 모델"로 표시할 것으로 봄(코드상 그렇게 읽힘). M10a 테스트로 확인.
- 진행 중인 다른 채팅(UI 개선)이 ModelsRoles.swift·EyeApp.swift·Settings.swift를 건드리면 M10d·M11 시작 전에 줄 번호 다시 확인.
