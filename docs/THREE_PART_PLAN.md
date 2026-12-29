# 세 묶음 구조 전환 계획: ① 모델 · ② 채팅 · ③ Eye (2026-12-24, HEAD 43c7612)

상태: 완료(남은 것: E단계, D6 선택). 40/40(D5)까지 2026-12-26에 끝났다. D0 재측정(35/40)이 AICloud·AILocal NO-GO라서 D1~D3(36·36b·37·38/40)은 모듈을 만들지 않고, 36/40이 그 대신 AIRuntime 파일 이름 접두사 정리와 local→cloud 끊기를 했다(docs/three-part-measure.md "D0 재측정" 대체안·결과). UI 개선은 17e9ed3에서 끝났다. 그 commit이 ChatWindow·Discussion·ProjectChat·Attachments·SettingsWindow를 고쳐서 이 문서의 줄 번호(43c7612 기준)는 어긋날 수 있다. 각 TODO는 시작할 때 함수 이름으로 다시 찾는다.
근거: 코드를 직접 읽고 `rg`와 짧은 스크립트로 셌다. 숫자는 이 HEAD 기준이라 시작할 때 P0-1에서 다시 잰다.
검토: 초안을 ChatGPT (학교)가 리뷰했다. 받아들인 것: 실행 계약 이름을 먼저 typealias로, 취소 토큰의 Process 문제, `ModelPick`을 enum으로, effort 저장, C1·C2 순서, boundary 줄 교체, G8 범위, 하위 폴더 대안 폐기.
관계: `docs/MODEL_HUB_PLAN.md`(M7~M13)를 포함한다. 그 문서의 M8·M9 절(바꿀 줄 번호, 인자 비교 테스트)은 그대로 쓴다. **M10의 ModelHub 위치와 M12의 모듈 모양은 이 문서로 바뀐다**(2.4절).

---

## 0. 목표

### 0.1 끝났을 때 참이어야 하는 것 (전부 기계로 확인)

| # | 문장 | 확인 방법 |
|---|---|---|
| T1 | ~~모듈이 공용 기반 + 세 묶음으로 나뉜다~~ **취소(D0 NO-GO, 35/40)**: ① 안은 모듈 대신 AIRuntime 파일 이름 접두사(`CLI*`·`Cloud*` / `Local*` / 나머지 창구)로 나눈다(36/40) | ~~`tools/module_graph.txt`가 2.2절과 같음~~ → `python3 tools/probes/three_part_measure.py`의 cloud↔local 0 (docs/three-part-measure.md "대체안 결과") |
| T2 | ②·③ 모듈은 ①에서 `AIRuntime`(창구)와 `AIModels`(값 타입)만 import한다 | G1: ②·③ 줄에 `AICloud`·`AILocal`이 없음 |
| T3 | ②와 ③은 서로 import하지 않는다 | G1: AIChat 계열 줄에 AIEye가 없고, AIEye 줄에 AIChat 계열이 없음 |
| T4 | ②·③ 코드에 provider 상수 비교가 없다 (`.claude` `.codex` `.gemini` `.ollama`) | 새 검사 G8 = 0 |
| T5 | 기능은 모델을 role로 고른다 (`ModelHub.pick`) | G8: `CloudPick`, `EyeCloud.pick`, `ImageEngine.chosen` 등 0 |
| T6 | 모델 목록과 수준은 창구가 준다 (`ModelHub.models / info / candidates / usage`) | G8: `CloudModels`, `Illuminati`, `LocalModel`, `MLXCluster` 직접 참조 0 |
| T7 | 실행도 창구로 한다 (`ModelHub.ask / stream / draw / screenSession`). `Answerer`는 public이 아니다 | S2 boundary에 `Answerer` hidden 줄 |
| T8 | 사용자가 보는 동작은 그대로다. 화면이 바뀌는 건 모델 창의 클라우드 섹션(A11) 하나 | 단계마다 전체 테스트 + 5절 실기 확인 |

### 0.2 하지 않는 것
- 별도 앱, 데몬, Eye helper app. 조건이 생기면 따로 계획한다((별도 방향 문서, repo 밖)).
- `Account.Provider` raw value 변경. 옛 UserDefaults 키 삭제(`eyeBrain`, `eyeModel`, `pictureModel` 등은 새 형식으로 옮기기만 하고 키는 남긴다).
- AIChat을 여러 모듈로 쪼개기. 채팅 내부 정리(E단계)는 하지만, 모듈 분리는 재측정이 GO일 때만 한다.
- `AIRuntime` 모듈 이름 바꾸기. 수십 곳의 import를 건드려서 마지막 선택(D6)으로만 남긴다.
- 새 "Core"/"Common" 모듈. MODULES.md가 금지한다.

---

## 1. 지금 상태 (직접 셈)

### 1.1 모듈과 크기

| 모듈 | 줄 | 의존 | 묶음(목표) |
|---|---:|---|---|
| AILocalization | 26 | – | 공용 기반 |
| AIAccounts | 270 | – | 공용 기반 |
| AIModels | 296 | Accounts, Localization | ① |
| AIRuntime | 12,288 | + Models | ① (나중에 창구 + AICloud + AILocal) |
| AIWorkspace | 2,288 | + Runtime | ② |
| AIProjects | 9,117 | + Workspace | ② |
| AIChatRecords | 475 | + Workspace | ② |
| AIChat | 29,547 | + Projects, Spaces, ChatRecords | ② |
| AISpaces | 2,174 | Accounts, Localization | ② |
| AIAssistant | 6,038 | + Workspace (Runtime은 인터페이스만) | ② |
| AIRemote | 4,072 | Localization | ② |
| AIIntegrations | 14,834 | + Workspace (Runtime은 인터페이스만) | ② (Eye 파일은 ③으로) |
| App `app/macos` | 21,793 | 전부 | 연결·화면 |

### 1.2 기능이 모델 코드를 얼마나 직접 만지나

AIRuntime public 타입이 쓰인 횟수(단어 일치). `Illuminati`는 `Illuminati.` 형태만 셌다(앱 이름 문자열 제외).

| AIRuntime 타입 | AIChat | App의 Eye 파일 | App 나머지 | 그 외 |
|---|---:|---:|---:|---|
| `Answerer` | 34 | – | 6 | Workspace 4 |
| `Illuminati.` | 71 | – | 43 | Projects 3 |
| `ImageEngine` | 34 | – | 22 | |
| `PictureSettings` | 25 | – | – | |
| `LocalModel` | 24 | – | 123 | |
| `CloudModels` | 23 | 5 | 7 | |
| `CloudEffort` | 15 | – | 9 | Projects 1 |
| `MLXCluster` | 9 | – | 57 | |
| `LocalGauge` / `LocalWatch` | 13 / 3 | – / 1 | 12 / 13 | |
| `LocalHands` / `LocalChat` / `LocalStats` | 10 / 6 / 6 | – | 5 / – / – | Workspace 2 |
| `NativeSessions` | 8 | – | 3 | Workspace 1, ChatRecords 2 |
| `CloudPick` | 6 | 18 | – | |
| `EyeCloud` | – | 24 | – | Eye 코어 4(주석) |
| `EyeEngine` | – | 47 | 22 | |
| `AIUsage` | 26 | 2 | 18 | |
| `DebateCancellation` | 44 | 7 | 23 | Projects 55, Workspace 7 |
| `RunConditions` | 9 | 2 | 13 | Projects 1 |

provider 상수(`.claude` 등) 등장: AIChat 약 200곳(Solo 42, Discussion 20, ProjectChat 18, ChatWindow 18, ChatRecords 14, Pictures 11, Meeting 10, Route 9. `~/.claude` 같은 경로 문자열 포함이라 P0-1에서 코드만 다시 센다). App의 Eye 파일 6, Eye 코어 1.

### 1.3 이 숫자에서 읽히는 것

1. **Eye 코어는 이미 가장 잘 떨어져 있다.** AIIntegrations의 `Eye*.swift` 17개(5,536줄)는 AIRuntime도 AIChat도 import하지 않는다(import는 AIAccounts·AILocalization뿐). 모델은 `EyeBrain`(로컬 vision 세션)과 `EyeRunHost`(클라우드 한 단계, 판정, 취소) protocol로 받는다. 모델을 직접 부르는 코드는 **App의 `EyeApp.swift`**에 있다: `LocalEyeBrain`(30~115행), `EyeModelChoice`(116~145행), `EyeController`(148~795행).
2. **비서(AIAssistant)도 같은 모양이다.** `runTurn`, `runDigest`, `runResearch` closure를 App(`AssistantApp.swift`)이 `Answerer.ask`로 채운다.
3. **채팅(AIChat)만 예외다.** AIRuntime를 직접 import해서 모델 고르기(`CloudPick`, `ImageEngine.chosen`), 수준 묻기(`LocalModel.tier`, `MLXCluster.isPair`, `Illuminati.*`), provider 분기를 모두 자기가 한다. 다만 실행 자체는 이미 `Answerer.ask(account, …)` 한 함수로 모여 있다. 테스트용 closure(`debateAnswer`, `collaborationAnswer`, `workspaceAnswer`, `pictureAnswer`, `localDraw`. Discussion.swift 104~190행)라는 seam도 있다.
4. **Eye와 Mac 제어는 서로 얽혀 있다.** `MacControl.swift`(957줄)는 `EyeHands`·`EyeMarkSnapshot`·`EyeEscGuard`를 쓴다. Eye 쪽은 `MacControl.HandError`·`MacControl`·`UIItem`(MacElements.swift, 642줄)을 쓴다. 그래서 둘은 같이 옮겨야 한다. MacControl을 쓰는 곳은 App(ToolHub, Settings, AISettingsGrid, RunConditionsApp)뿐이고 AIChat은 안 쓴다.
5. **AIWorkspace가 AIRuntime에서 쓰는 건 둘뿐이다.** `LocalAgent.Output` 15회, `Answerer.chromeTools` 1회.
6. **이전 계획과 규칙이 충돌한다.** `docs/MODEL_HUB_PLAN.md` M12의 `AIRunCore`는 MODULES.md의 "Core/Common 모듈 금지"에 걸린다. 공용 실행 타입은 그 개념을 가진 가장 낮은 모듈(`AIModels`)로 보내야 한다(D1).

---

## 2. 목표 구조

### 2.1 묶음과 모듈

| 묶음 | 모듈 | 하는 일 |
|---|---|---|
| 공용 기반 | AILocalization, AIAccounts | 문구, 계정, 폴더, Enterprise 잠금 |
| ① 모델 | **AIModels** | 값과 규칙: 모델 레코드, role, 선택값, `ModelRef`/`ModelInfo`/`ModelAsk`, 실행 계약 값(`RunConditions`, `RunCancellation`, `RunProgress`, `ModelFailure`, `AIUsage`). 프로세스·네트워크 없음 |
| ① 모델 | **AICloud** (D3) | CLI 어댑터(Claude·Codex·Gemini), 카탈로그, 쿼터 읽기, 네이티브 세션, Codex app-server, steering |
| ① 모델 | **AILocal** (D2) | Illuminati(로컬 AI 항목), Ollama·MLX·서버, 그림 엔진, Eye 화면 엔진, 저장소, 로컬 agent |
| ① 모델 | **AIRuntime = 창구** | `ModelHub`(목록·수준·고르기·실행), Answerer 공통 흐름(internal), resolver, 토큰 장부 |
| ② 채팅 | AIChat, AIChatRecords, AIProjects, AIWorkspace, AISpaces, AIAssistant, AIRemote, AIIntegrations | 채팅, 프로젝트·TODO, 비서, Spaces, iPhone, 외부 MCP |
| ③ Eye | **AIEye** (C4) | Eye 루프·손·귀·화면·마크, Mac 제어(MacControl·MacElements), Eye 프롬프트·벤치, Eye 패널·오버레이·모델 메뉴 |
| 연결 | App | 시작, 메뉴, 설정 창 틀, ToolHub(Mac 도구를 채팅에 꽂기), 모델 창 |

### 2.2 최종 `tools/module_graph.txt` (D4 뒤)

```
AILocalization:
AIAccounts:
AIModels: AIAccounts AILocalization
AICloud: AIAccounts AILocalization AIModels
AILocal: AIAccounts AILocalization AIModels
AIRuntime: AIAccounts AILocalization AIModels AICloud AILocal
AISpaces: AIAccounts AILocalization
AIWorkspace: AIAccounts AILocalization AIRuntime AIModels
AIProjects: AIAccounts AILocalization AIRuntime AIWorkspace AIModels
AIChatRecords: AIAccounts AILocalization AIRuntime AIWorkspace AIModels
AIChat: AIAccounts AILocalization AIRuntime AIWorkspace AIProjects AISpaces AIChatRecords AIModels
AIIntegrations: AIAccounts AILocalization AIRuntime* AIWorkspace AIModels*
AIEye: AIAccounts AILocalization AIModels AIRuntime
AIRemote: AILocalization
AIAssistant: AIAccounts AILocalization AIRuntime* AIWorkspace AIModels*
```

- `AICloud`·`AILocal` 줄을 가진 건 AIRuntime뿐이다. 그래서 T2는 G1이 막는다.
- App은 모델 창(ModelsEngines, LocalModels, MLXModels, Settings의 로컬 모델 탭)을 위해 AILocal·AICloud를 import해도 된다. 모델 창은 ①의 관리 화면이고, App이 원래 화면 자리다. 단 App의 **기능 연결 코드**(EyeApp 잔여, AssistantApp, ToolHub)는 창구만 쓴다. 이건 G8이 파일 단위로 본다.
- AIEye는 AIWorkspace를 쓰지 않는다(지금 Eye 파일 import 확인). 필요가 생기면 그때 graph 승인.

### 2.3 창구 API (AIModels 값 + AIRuntime `ModelHub`)

```swift
// ── AIModels: 값과 규칙 (A7) ──
public enum ModelKind { case cloud, local }
public enum ModelTier: Int, Comparable { case small, medium, large }          // 빠름 / 정확 / 큰 로컬
public enum ModelAbility: Hashable {
    case vision, tools, pictures, web, searchOnly, streams, sessions, effort,
         ephemeral        // 기록 안 남기는 실행 (--no-session-persistence / --ephemeral): Eye가 요구
    case youtube          // YouTube 링크를 읽음 (지금 Solo.swift 873행의 Gemini 분기)
}
public enum ModelRef: Codable, Hashable {
    case local(recordID: String)                                   // "eye:mlx-community/…", Illuminati spec id
    case cloud(accountID: String, model: String?, effort: String?)
}
public struct ModelInfo {                                          // "목록과 수준"의 한 줄
    public let ref: ModelRef, title: String, shortTitle: String
    public let kind: ModelKind, company: Account.Provider          // company는 "같은 회사인가" 비교용
    public let tier: ModelTier, abilities: Set<ModelAbility>
    public let personal: Bool                                      // 학교·Enterprise 계정이 아님
    public let pair: Bool                                          // MLX 두 대
    public let promptBudget: Int?                                  // 로컬 tier별 길이, Gemini 180000
    public let unusable: String?                                   // 지금 못 쓰는 이유 (로그인, 쿼터 0, credits, 오프라인)
}
public enum ModelChoice: Codable, Hashable { case auto(ModelTier), fixed(ModelRef), localOnly }
public struct ModelAsk {                                           // 기능이 매번 넘기는 조건
    public var need: Set<ModelAbility> = []
    public var allowed: (Account) -> Bool = { _ in true }          // 회사 잠금, 동의, 화면 권한: 판단은 기능 몫
    public var score: ((ModelInfo) -> Double?)? = nil              // 용도별 성적 (Eye 벤치). nil이면 ①의 일반 순서
    public var skip: Set<String> = []                              // 이번 실행에서 실패한 모델 (credits 등)
}
public enum ModelPick {                                            // Optional로는 "없음"과 "고른 게 못 씀"을 못 나눔
    case picked(ModelInfo, note: String?)    // note: Auto가 바꿨을 때 "Haiku 못 씀(쿼터) → Terra"
    case unavailable(String)                 // 고정 선택이 지금 못 씀: 대체 없음 (43c7612 규칙)
    case none(String)                        // 고를 수 있는 모델이 없음 (이유)
}
public struct ModelTurn: Codable, Hashable { public let role: String; public let text: String }   // encodeChat용. AIChat 타입을 안 씀
// ModelRole에 추가: kinds: Set<ModelKind>, 새 role chatJudge("chat.judge"), eyeStep("eye.step")
// 기존 role(eye.pointer, image.draw, image.edit, music.gen)은 그대로

// 실행 계약 이름은 두 번에 나눈다.
// A7: AIRuntime에 새 이름을 typealias로 먼저 만든다 (RunCancellation = DebateCancellation, RunProgress = AnswerProgress,
//     ModelFailure = Answerer.Failure). ModelHub와 B단계는 처음부터 새 이름을 쓴다.
// D1: 실제 타입을 AIModels로 내리고, 옛 이름을 typealias로 남긴다. RunConditions, AIUsage, UsageWindow,
//     LocalAgent.Output도 같이 내린다. DebateCancellation은 지금 Process를 붙잡고 끝내므로(Cancellation.swift)
//     그대로 내리면 "프로세스 없음" 약속이 깨진다. D1에서 먼저 "취소 때 부를 closure 등록" 방식으로 바꾸고,
//     Process 연결은 AIRuntime/AICloud의 함수로 남긴다(다른 모듈 타입의 extension은 금지라 static 함수로).

// ── AIRuntime: 창구 (A8~A10) ──
public enum ModelHub {
    // 목록과 수준
    public static func models(for account: Account) -> [ModelInfo]          // CloudModels.choices + Illuminati.models
    public static func info(_ account: Account) -> ModelInfo                // 그 계정이 지금 쓰는 모델
    public static func info(_ ref: ModelRef) -> ModelInfo?
    public static func candidates(_ role: ModelRole, _ ask: ModelAsk) -> [ModelInfo]   // 메뉴용, unusable 포함
    public static func usage(_ account: Account) -> AIUsage?
    public static var online: Bool                                           // CloudPick.online
    public static var localLoad: LocalLoad { get }                           // 채팅의 로컬 칩 (LocalGauge·LocalWatch 요약)
    // 고르기
    public static func pick(_ role: ModelRole, _ ask: ModelAsk) -> ModelPick
    public static func choice(_ role: ModelRole) -> ModelChoice
    public static func set(_ role: ModelRole, _ choice: ModelChoice)
    public static func chatModel(_ account: Account) -> ModelRef             // 계정별 채팅 모델 (role 아님)
    public static func setChatModel(_ account: Account, _ ref: ModelRef)
    // 실행: 계정으로 부르면 그 계정의 채팅 모델, ref로 부르면 pick이 고른 모델·effort 그대로
    public static func ask(_ account: Account, _ request: ModelRequest, cancel: RunCancellation?,
                           progress: ((RunProgress) -> Void)?) -> Result<String, ModelFailure>
    public static func ask(_ ref: ModelRef, _ request: ModelRequest, cancel: RunCancellation?) -> Result<String, ModelFailure>
    public static func stream(_ ref: ModelRef, _ request: ModelRequest, cancel: RunCancellation?,
                              onText: @escaping (String) -> Void) -> Result<String, ModelFailure>
    public static func encodeChat(system: String, turns: [ModelTurn], user: String, for account: Account) -> String  // LocalChat.encode
    public static func draw(_ ref: ModelRef, prompt: String, edit: URL?, cancel: RunCancellation,
                            progress: @escaping (Int, Int) -> Void) -> Result<Picture, ModelFailure>  // ImageEngine.draw
    public static func newPictures(_ account: Account, since: Date, sessions: [String]?) -> [URL]   // Pictures.swift 398~406
    public static func screenSession(_ ref: ModelRef) -> ScreenModelSession?   // EyeEngine 래핑 (C1)
    public static func sessions(_ account: Account) -> SessionStore?           // NativeSessions (eligible/ask/turnMarker/directory)
}
public struct ModelRequest { prompt, images: [URL], web: Bool, session: String?, timeout: TimeInterval, run: RunConditions,
                             ephemeral: Bool }   // true인데 그 모델이 기록 없는 실행을 못 하면 조용히 남기지 않고 실패
// ModelRequest는 RunConditions를 담아서 A10에서는 AIRuntime에 두고, D1에서 AIModels로 내린다.
// 규칙: ModelHub의 public 선언은 AIModels·AIAccounts·Foundation 타입만 쓴다. AICloud·AILocal 타입이 public
// 시그니처에 나오면 Swift가 하위 모듈에도 그 모듈을 읽게 해서 ②·③ dependencies에 `AILocal*`이 필요해진다
// (지금 `AIModels*` 표시가 그 이유다). D4에서 S1 스냅샷으로 확인한다.
public protocol ScreenModelSession: Sendable {                     // EyeEngine의 지금 함수들 그대로 (EyeApp.swift 30~115행이 감싸는 것)
    var isOn: Bool { get }; func start(…); func stop()
    func keyframe(…); func delta(…); func decide(…); func checkpoint(_:); func restore(_:); func reset()
}
```

원칙:
- **수준은 두 종류다.** 일반 수준(tier, abilities, personal, unusable, usage)은 ①이 갖는다. 용도별 성적(Eye 벤치: Sonnet·Terra 20/20, Haiku 17/20)은 기능이 `ModelAsk.score`로 넘긴다. 그래서 ①은 "Eye에는 Sonnet"을 모른다. Eye의 벤치 표는 모델 이름 단어로 키를 잡아서 provider 상수 없이 쓸 수 있다(`EyeCloud.bench`가 이미 그 방식).
- **판단은 기능 몫이다.** 회사 잠금, Eye 동의(`EyeConsent`), 화면 권한은 기능이 `ask.allowed`로 넘긴다. 지금과 같다.
- **고정 선택은 대체하지 않는다.** `ModelChoice.fixed`가 못 쓰는 상태면 `pick`은 nil과 `why`를 준다. 다른 계정으로 넘기지 않는다(43c7612 규칙). 이건 테스트로 고정한다.
- **계정별 채팅 모델은 role이 아니다.** 계정 하나 = 채팅 참여자 하나이고, 그 계정이 쓸 모델이다. `chatModel/setChatModel`로 따로 둔다.
- **"누가 답하나"(AutoPick: 쿼터 여유, lead와 다른 회사의 reviewer)는 채팅 정책이다.** 채팅에 남긴다. 다만 쿼터는 `ModelHub.usage`, 클라우드 여부는 `info.kind`로 읽는다.

### 2.4 이전 계획에서 바뀌는 것

| 항목 | docs/MODEL_HUB_PLAN.md | 이 문서 | 이유 |
|---|---|---|---|
| ModelHub 위치 | AIModels + resolver 등록 | **AIRuntime** (값 타입만 AIModels) | 기능은 이미 AIRuntime를 import한다. 창구를 AIRuntime에 두면 등록 장치도, 방향 뒤집기도 필요 없다. D단계 뒤 AIRuntime는 AICloud·AILocal 위의 얇은 창구가 된다 |
| 공용 실행 타입 | 새 모듈 AIRunCore | **이름은 A7에 typealias로, 실제 타입은 D1에 AIModels로** | Core/Common 모듈 금지. AIModels의 약속이 "데이터만"에서 "데이터 + 실행 계약 값(프로세스를 띄우거나 끝내지 않음, 네트워크 없음)"으로 바뀌어서 승인 필요. 취소 토큰은 Process를 안 잡게 먼저 바꿈 |
| NO-GO 대안 | AIRuntime 안 `Cloud/`·`Local/` 하위 폴더 | **파일 이름 접두사**(Cloud*·Local*) | `tools/build_modules.sh`가 `"$DIR"/*.swift`만 컴파일하고 check_modules.py도 `*/*.swift`만 본다. 하위 폴더는 빌드에서 빠진다 |
| EyeCloud | 측정 뒤 판단 | **나눔**: 프롬프트·파싱·판정·벤치는 ③, 계정·모델 적합성은 ① | 아래 C2 |
| Eye 모듈 | 없음 | **AIEye**(C4), MacControl·MacElements 포함 | 1.3의 4번 |

---

## 3. 단계

순서: **P0 준비 → A ① 창구 → (B ② 채팅, C ③ Eye는 병렬 가능) → D ① 모듈 분리 → E 채팅 내부 정리**.
A~C는 모듈을 새로 만들지 않는다(C4 빼고). 동작이 같아야 통과한다.

### P0. 준비

**P0-1 측정 문서** (`docs/three-part-measure.md`, 코드 변경 없음)
- `docs/MODEL_HUB_PLAN.md` M7(AIRuntime를 cloud/local/common으로 나눴을 때 오가는 internal 이름)을 그대로 하고, 다음을 더 잰다.
  - 1.2절 표를 같은 스크립트로 다시 센다(provider 상수는 문자열·주석 제외).
  - Eye 묶음 후보(Eye 17개 + MacControl + MacElements + App의 Eye 3파일 + EyeCloud 프롬프트 부분)와 나머지 사이의 internal 이름 수.
  - `EyeController`가 AppModel(계정, 사용량, 설정, 채팅 기록)에서 읽는 이름 목록. C3 seam의 크기다.
  - AIWorkspace의 `LocalAgent.Output`, `Answerer.chromeTools` 쓰임.
- 측정 스크립트는 `tools/probes/three_part_measure.py`로 남겨서 같은 HEAD에서 같은 숫자가 나오게 한다.
- 완료: 문서에 숫자와 이름 목록, AIEye·AICloud/AILocal 각각의 GO/NO-GO 예비 판단이 있다.
- 결과(2026-12-25, HEAD 77c2fa1): `docs/three-part-measure.md`. AIEye 예비 GO(C5는 조건부), AILocal 조건부 GO, AICloud 예비 NO-GO(M9 뒤 D0에서 재측정).

**P0-2 G8 "모델 직접 호출" 검사 (경고 전용, 가드 변경이라 승인 필요)**
- `tools/check_modules.py`에 fast 검사 하나를 추가한다. `tools/model_access.txt`(새 파일)의 규칙을 읽는다: `범위<TAB>금지 이름 정규식<TAB>이유`.
  ```
  app/modules/AIChat	\b(CloudPick|EyeEngine|EyeCloud|ImageEngine|PictureSettings|LocalModel|LocalChat|LocalGauge|LocalWatch|LocalStats|LocalHands|MLXCluster|CloudModels|CloudEffort|NativeSessions|Answerer)\b	창구(ModelHub)로
  app/modules/AIChat	(?<![\w"/~])\.(claude|codex|gemini|ollama)\b|\bProvider\.(claude|codex|gemini|ollama)\b	provider 상수 대신 info.kind / abilities
  app/modules/AIChat	\bIlluminati\.(?!id\b|name\b)	로컬 AI 항목은 info/models로
  app/modules/AIIntegrations/Eye*.swift	(같은 목록)
  app/modules/AIProjects	(같은 목록)
  app/modules/AIWorkspace	(같은 목록)
  app/modules/AIChatRecords	(같은 목록)
  app/macos/Eye*.swift	(같은 목록)
  app/macos/AssistantApp.swift	(같은 목록)
  app/macos/ToolHub.swift	(같은 목록)
  ```
- App의 **모델 화면과 시작 코드**(ModelsEngines, ModelsRoles, LocalModels, MLXModels, LocalHUD, Login의 Ollama 설치, UsagePanel, MenuCards, TokenStats, Settings의 로컬 모델 탭, main.swift의 시작·종료)는 ①의 관리 화면이라 범위에서 뺀다. 그 목록은 `tools/model_access.txt`에 이유와 함께 적는다.
- 매칭 전에 주석과 문자열을 지운다(G5가 쓰는 방식). `~/.claude` 경로 문자열이 걸리지 않게. 반대로 `Account.Provider.claude`처럼 이름을 붙인 형태는 걸리게(앞 글자가 `r`이라 첫 식의 lookbehind에 빠지므로 `\bProvider\.` 식을 따로 둔다). 이 두 경우를 검사 자체의 테스트(`tools/test_module_dependencies.py` 옆)에 넣는다.
- 처음에는 G4처럼 **경고만** 하고 파일별 개수를 찍는다. 이 숫자가 B·C 단계의 진행 막대가 된다. 0이 된 범위부터 실패로 바꾼다(B9, C6. 매번 승인).
- D4 뒤에도 남긴다. graph가 AICloud·AILocal import는 막지만, AIRuntime에 남는 public 이름(예: 창구 아래의 Answerer 잔여)이나 App 기능 연결 파일은 graph로 못 막는다.
- 완료: `zsh tools/check_modules.sh`가 개수를 찍고, `tools/module_guard.sha256` 갱신, MODULES.md Guards 표에 G8 줄 추가.

---

### A. ① 창구 만들기 (모델 묶음 안, 기능 동작 그대로)

A1~A6은 `docs/MODEL_HUB_PLAN.md` M8·M9와 같다. 그 문서의 "바꾸는 곳 / 그대로 두는 곳 / 완료 확인"을 TODO detail에 그대로 쓴다. 여기서는 더하는 것만 적는다.

**A1 = M8a** ProviderTraits(AIAccounts) + AIRuntime 안의 trait 질문 교체.
- 더할 trait: `paints`(Codex·Gemini 그림. Pictures.swift 23행 `paints`), `youtube`(Gemini), `ephemeral`. 2.3의 `ModelAbility`와 이름을 맞춘다. A9에서 `ModelInfo.abilities`가 trait + 모델별 값(vision 등)을 합친다.

**A2 = M8b** AIChat·App의 trait 질문 교체.
- 대상: Solo.swift(상수 42곳), ChatWindow, Discussion, ProjectChat, Pictures, Meeting, Route, Peer, Debate, KnowledgeReview, App의 Settings·AISettingsGrid·RunConditionsApp.
- 분류 규칙: `[.claude, .codex, .gemini].contains(x.provider)` → `x.isCloud`(AIAccounts 편의 속성, `traits.kind == .cloud`). `== .ollama` → `x.isLocal`. `a.provider != b.provider`(다른 회사 reviewer) → 그대로(회사 비교는 허용). 상수가 프롬프트 문구를 고르는 곳(Solo.swift 1357행 "Run commands only to look"은 Claude 전용) → A3~A5에서 어댑터의 `promptNotes`로.
- 완료: AIChat의 provider 상수가 P0-1 기준에서 절반 이하. 남은 건 목록으로 문서에.

**A3~A6 = M9a~d** CLI 어댑터. 더할 것:
- `CLIAdapter.newPictures(since:sessions:)`. Pictures.swift 398~406행의 `newCodexImages`·`newGeminiImages`를 어댑터로 옮긴다(Codex·Gemini가 만든 그림 파일 찾기는 CLI 지식이다).
- `CLIAdapter.promptNotes(terminal:)`. A2에서 남긴 provider별 프롬프트 문구.

**A7 = M10a** AIModels 값 타입
- 새 파일 `app/modules/AIModels/ModelHubValues.swift`: 2.3의 `ModelKind`, `ModelTier`, `ModelAbility`, `ModelRef`, `ModelInfo`, `ModelChoice`, `ModelAsk`, `ModelPick`.
- `ModelRole`에 `kinds` 추가, 새 role `chatJudge`·`eyeStep`. `ModelRole.all`에 넣되 모델 창(ModelsRoles.swift)은 A11 전까지 로컬 role만 그리게 필터한다(화면 변화 0).
- models.json `roles` 값 형식 확장: 기존 `"eye:<repo>"` = `.fixed(.local)`. 새로 `"auto:small"`·`"auto:medium"`, `"cloud:<accountID>|<model>|<effort>"`(effort는 빈 칸 가능. 지금 `eyeBrain`의 `"cloud:<id>|<model>"`도 effort 없이 그대로 읽음), `"local"`. 새 필드는 없다.
- AIRuntime에 실행 계약의 새 이름을 typealias로 만든다: `RunCancellation`, `RunProgress`, `ModelFailure`. 2.3 끝의 설명대로 A10·B단계가 처음부터 이 이름을 쓰게 하려는 것이다. 타입 자체는 D1까지 그대로다.
- 테스트(`tools/tests/models_contract.swift`): ① 옛 models.json(roles가 eye:/image:만)이 그대로 읽힘 ② 새 값 왕복 ③ 모르는 값 → role 기본값 ④ 옛 앱 디코더(지금 `ModelChoices.init(from:)`)가 새 파일을 읽어도 throw하지 않음.
- 문서: `docs/api/AIModels.txt`, MODULES.md의 AIModels 공개 이름 이유.

**A8 = M10b** `ModelHub` 고르기 (AIRuntime)
- 새 파일 `app/modules/AIRuntime/ModelHub.swift`(public 창구)와 `CloudResolver.swift`·`LocalResolver.swift`(internal).
- `CloudResolver`: `CloudPick.best`(CloudPick.swift 30~47행)와 `EyeCloud.pick`(41~68행)·`midModel`(70~75행)을 하나로 합친다. 정책은 데이터 표로 둔다: tier `.small` = 회사별 작은 모델(Claude "haiku", 그 외 `smallModel(ids)`, Gemini는 Google에 닿을 때만), tier `.medium` = Claude "sonnet", 그 외 `midModel(ids)`. 루프는 "허용되고, 로그인됐고, 남은 양이 가장 많은 계정" 하나. `ask.score`가 있으면 그 점수가 먼저다.
- `LocalResolver`: role별 로컬 기본값(`eye.step` → `eye.pointer`의 모델, `chat.judge` → 답하는 로컬이 large일 때 그것).
- `ModelChoice` 저장은 AIModels의 `ModelStore.set/model(for:)` 위에 얹는다.
- 이 단계에서는 **기능 쪽을 아직 안 바꾼다**. `CloudPick.best`·`EyeCloud.pick`은 내부에서 `CloudResolver`를 부르는 얇은 함수로 남긴다(B2·C1에서 삭제).
- 테스트: 지금의 `testRouteJudged`(tools/tests/project_work.swift 937행), `testEyeModelChoice`, `testEyeCloud`가 그대로 통과. 새 테스트: 같은 입력이면 옛 `CloudPick.best`·`EyeCloud.pick`과 새 `ModelHub.pick` 결과가 같음(계정 조합 표 10개), 고정 선택이 쿼터 0이면 `.unavailable(why)`(다른 계정 아님), Eye는 Enterprise 계정 제외, 채팅 판정은 자동·고정 모두 `Enterprise.permits` 적용, 오프라인이면 local, 고른 effort가 `ModelRef`에 남음.

**A9** `ModelHub` 목록과 수준 (새 단계)
- `models(for:)`: 클라우드 계정이면 `CloudModels.choices(account)`, Illuminati면 `Illuminati.models` → `ModelInfo`. tier: 클라우드는 `CloudPick.smallWords`·`EyeCloud.midWords` 단어 규칙으로, 로컬은 `LocalModel.tier`로. abilities: trait + 레코드값(vision, tools). `unusable`: `EyeCloud.unusable`(92~108행)의 일반 부분(로그인, 쿼터, credits로 막힌 모델, 목록에 없음)을 옮긴다.
- `info(account)`, `usage(account)`, `online`, `localLoad`(LocalGauge·LocalWatch 요약: 로드된 모델, 메모리, 여유).
- `candidates(role, ask)`: `EyeCloud.entries`(123~132행)·`excluded`(134~142행)의 일반 버전. Eye 메뉴와 모델 창이 같이 쓴다.
- 테스트: `EyeModelSettings`가 지금 그리는 메뉴 행(EyeModelSettings.swift 62~92행)과 `candidates(.eyeStep)` 결과가 같음.

**A10** `ModelHub` 실행 (새 단계)
- `ask`/`stream`: `Answerer.ask`/`stream`으로 넘기는 얇은 함수. `ModelRequest`는 지금 `Answerer.ask` 인자를 struct로 묶은 것뿐이다.
- `encodeChat` = `LocalChat.encode`, `draw` = `ImageEngine.draw`, `newPictures` = A3~A6의 어댑터, `sessions` = NativeSessions의 4개 함수(eligible, ask, turnMarker, directory).
- `screenSession`: `ScreenModelSession` protocol과 `EyeEngine`을 감싸는 구현 `LocalScreenSession`. 지금 `LocalEyeBrain`(EyeApp.swift 30~115행)이 하는 변환(Priority, Fed → 기능 쪽 타입) 중 **EyeEngine 쪽 값 그대로 내주는 부분**만 여기 온다. Eye 타입(`EyeFeed`, `EyeAnswer`)으로 바꾸는 건 Eye 쪽 일이다(C1).
- 완료: 창구 함수마다 옛 경로와 같은 결과를 내는 테스트 1개씩.

**A11 = M11a** 모델 창 클라우드 섹션 시안 → **사용자 승인**. **A12 = M11b** 구현.
- `docs/MODEL_HUB_PLAN.md` M11 그대로. 모델 창의 `eye.step`·`chat.judge` 행과 Settings › Eye의 모델 메뉴가 같은 `ModelHub.choice/set`을 쓴다.

#### A11 시안 (확정 2026-12-26, 사용자 결정 2026-12-25에 따라 AI가 점검·확정)

크기는 코드 그대로: 창 600×660(+제목줄 28), padding 14, 탭 Picker(segmented), 탭 안 VStack spacing 8, `LocalBox`(머리 11 semibold + detail 10, padding 가로 10·위 8·아래 2, 상자 아래 4, 모서리 8), `LocalRow`(이름 12 medium, detail·note 10, spacing 1, padding 가로 10·세로 5), `LocalNote`(10), 메뉴 폭 210(small). 모델 이름·계정은 예시다. 그림 생성 스크립트는 채팅 폴더 `a11/gen.py`(커밋 안 함).

![A11 용도 탭](images/a11-roles.ko.png)
![A11 Cloud tab](images/a11-cloud.en.png)

영어판·한국어판: `images/a11-roles.{ko,en}.png`, `images/a11-cloud.{ko,en}.png`.

**① 용도 탭 (ModelsRoles.swift)**
- 178행의 `kinds == [.local]` 필터를 뺀다. 순서는 `ModelRole.all` 그대로(눈/그림/음원 다음에 `채팅 판정`, `Eye: 판단 모델`). 기존 네 줄 위치가 안 바뀌게 하려고 재정렬하지 않았다.
- `Eye: 판단 모델` 행: detail = Eye의 `choiceTitle`(예 "☁︎ Claude (개인) · Sonnet", 자동이면 "자동 · 빠름 — Haiku"), note = "설정 › Eye › 모델과 같은 메뉴 · 고른 클라우드가 안 되면 멈춰요". 오른쪽은 `EyeModelCard`와 **같은 SwiftUI `Menu`**(행 = `EyeController.menuRows()`, 고르면 `picked(_:)` → 동의 묻기·엔진 전환 → 성공 때 `ModelHub.set(.eyeStep, …)`). `ModelHub.set`을 창이 직접 부르지 않는 이유: 동의(EyeConsent)와 로컬 엔진 재시작·되돌리기가 `setChoice`에 있어서, 직접 쓰면 두 화면의 결과가 달라진다. 읽기는 둘 다 `ModelHub.choice(.eyeStep)`라 한쪽에서 바꾸면 다른 쪽도 바뀐다. 이 창 메뉴에서는 "모델 관리…"를 뺀다(이미 그 창). Eye가 일하는 중이면 `canSwitch`로 잠근다.
- `채팅 판정` 행: 메뉴 = 자동 · 빠름(Haiku → ChatGPT 소형 → Gemini → 로컬), 자동 · 정확(Sonnet → Terra → 로컬), 계정별 `ModelHub.candidates(.chatJudge, …)`의 클라우드 모델, "이 Mac" 아래 **"로컬만" 한 줄**(= `.localOnly`, 답하는 큰 로컬 모델이 판정). 메뉴에는 개인·학교·회사 계정이 모두 후보로 나오고, 설정의 "지금 판정"은 잠금이 없을 때의 선택 결과를 보여 준다. 실제 판정은 `Enterprise.permits`를 따른다. 잠금이 없으면 모두, 조직 잠금이면 그 조직 계정만, 개인 잠금이면 개인 계정만 클라우드 후보가 된다. 저장은 `ModelHub.set(.chatJudge, …)`. 로컬 모델을 하나씩 고르게 하지 않은 이유: `RouteJudge.from`은 답하는 로컬 AI와 ref가 같을 때만 판정자로 받아서, 고정 로컬 모델은 조용히 규칙으로 떨어진다(LocalResolver도 "판정하려고 다른 큰 모델을 띄우지 않는다"). 고정 클라우드는 effort "low"로 저장한다(받지 않는 모델은 nil): candidates가 effort nil을 주면 Route가 계정의 채팅 effort로 판정을 돌린다. note는 평소 "AI별 설정 › 메시지 판정의 '지금 판정'과 같은 선택"이고, 그 카드가 "규칙만"이면 행을 흐리게(dimmed) 하고 note를 "'규칙만'이라 지금은 안 써요"/"Not used now: Rules only"로 바꾼다. 그 카드의 "지금 판정:" 줄은 `RouteJudging.status` → `ModelHub.pick(.chatJudge)`를 읽으니 같은 선택을 따른다(갱신·표시 보완은 아래 A12 메모).
- 두 메뉴 모두 클라우드 계정 머리줄 순서는 `model.accounts` 순서, 고른 항목에 ✓, 못 쓰는 항목은 회색 + 이유(`ModelInfo.unusable`, Eye는 자기 이유가 먼저: 화면 권한, usage credits).

**② 클라우드 탭 (새 app/macos/ModelsCloud.swift)**
- 탭 순서: 용도 · **클라우드 N** · Ollama · MLX · 로컬 서버 · Eye · 엔진. 용도 바로 다음인 이유: 용도의 메뉴가 클라우드와 로컬을 같이 고르므로, "무엇을 쓰나 → 어디 있나" 순서. N = 클라우드 계정 수. `LocalModelStore.Tab`에 `.cloud` 추가.
- 창 제목 "내 Mac 모델"/"Models on This Mac" → **"모델"/"Models"**(클라우드가 들어오므로). "내 Mac 모델"은 앱에서 로컬 종류 이름으로 계속 쓴다.
- 7칸이면 칸당 81.7pt라 영어 "Local Servers 1"이 잘린다 → 영어 탭 이름만 "Servers"로. 한국어 "로컬 서버 1"은 들어간다.
- 맨 위 한 줄(11pt secondary, Eye 탭 첫 줄과 같은 형식): "클라우드 계정 5개 · 목록은 각 계정 CLI에서 읽어요 · 지우기 없음".
- 계정마다 `LocalBox` 하나. 제목 = `EyeController.who`와 같은 "Claude (개인)" 형식. detail = `ModelHub.modelListStatus(account).message`, 없으면 "모델 N개"(Claude 고정 목록은 "앱에 들어 있는 목록 · N개"). 성공 시각은 지금 API가 안 주므로 그리지 않았다. 머리 오른쪽: `canRefreshModels`인 계정(ChatGPT, Gemini)만 ↻ 버튼(`refreshModels(force: true)`), 읽는 중(`refreshing`)이면 스피너. `ModelHub.modelsChanged` 알림으로 다시 그린다.
- 탭을 열 때 `canRefreshModels`인 계정마다 `ModelHub.refreshModels(account)`(force 아님)를 부른다. 카탈로그는 피커 열기·로그인·새로고침 때만 CLI를 부르므로, 안 부르면 한 번도 안 읽은 계정이 빈 상자로 남는다(하루 안에 읽었거나 15분 안에 시도했으면 카탈로그가 알아서 건너뜀).
- 행 = `ModelHub.models(for:)`의 각 `ModelInfo`: 이름(`shortTitle`) + 그림 아이콘(`abilities.contains(.vision)`, Gemini도 vision이라 표시), detail = 모델 id · 크기(tier: 작은/중간/큰) · 생각 수준 범위(`ModelHub.efforts`), note = **쓰는 곳**. 쓰는 곳 = (a) `ModelRole.all` 중 `ModelHub.choice(role)`이 `.fixed(.cloud(이 계정, 이 모델, effort))`인 role 이름(+effort), (b) `ModelHub.chatModel(account)`이 이 모델이면 "이 계정의 채팅"(+생각 수준). chatModel의 model이 nil(CLI 기본)이면 맨 위에 "자동 (CLI 기본 모델)" 줄을 하나 더 두고 거기 적는다. model이 목록에 없는 이름(직접 입력한 `opus[1m]` 같은 것, 목록에서 빠진 모델)이면 그 이름으로 줄을 하나 더 두고 detail "목록에 없는 모델"/"Not in the list", note "쓰는 곳: 이 계정의 채팅"을 적는다. role의 고정 모델이 목록에 없을 때도 같은 줄에 붙인다. 자동 role이 지금 고른 모델은 적지 않는다: 사용량에 따라 분마다 바뀌고, 용도 탭 detail("지금 …")이 이미 보여준다.
- **지우기·고정(📌) 버튼 없음**(클라우드 모델은 `removable` false 취급). 오른쪽 칸은 비운다.
- 계정 단위 상태는 상자에 한 번만: 목록 상태는 머리 detail(주황: 다시 로그인 필요·접근 제한), 사용량 없음·오프라인·로그인은 첫 줄 `LocalNote`(warn)로 쓰고 행은 그대로 둔다(같은 이유를 행마다 반복하지 않음). `.signedOut`이면 카탈로그가 목록을 지우므로 행 없이 "다시 로그인하면 목록을 읽어요"만. `.restricted`(API 키·조직 정책 제한)도 목록이 지워지지만 로그인으로 풀리지 않으니 detail "계정에서 모델 목록에 접근할 수 없어요"(지금 `catalogStatus` 문구)와 note "이 계정의 채팅은 CLI 기본 모델로 해요"만. `.unavailable`(오프라인·시간 초과)이면 이전 목록 행 + detail "이전 목록 · 마지막 확인 …".
- 학교·회사(`isSchool`, Enterprise) 계정: 일반 `LocalNote`로 "Eye는 이 계정을 쓰지 않아요. 잠금이 없거나 이 조직으로 잠긴 채팅에서는 판정에 쓸 수 있어요."를 표시한다. Gemini: 회색 `LocalNote` "Eye 후보 아님: 지원 안 함(그림을 파일로만 읽어요)". ①의 Eye 메뉴에서는 이 계정들을 이유와 함께 회색 한 행으로 표시한다.
- 이 탭에서는 아래 저장 위치 줄(`storageLine`, 이 Mac 디스크 이야기)을 숨긴다.

**상태별 (34/40 확인용)**

| 상태 | 용도 탭 | 클라우드 탭 |
|---|---|---|
| 판정 "규칙만" | 채팅 판정 행 dimmed + note | 변화 없음 |
| Eye 작업 중 | Eye: 판단 모델 메뉴 잠김(`canSwitch`) | 변화 없음 |
| 고른 클라우드 모델이 목록에서 사라짐 | 메뉴에 그 항목 ✓ + 회색 "사용 불가"(choice에서 그림, 다른 모델로 안 바꿈) | 해당 행 없음 |
| 오프라인 | 메뉴 클라우드 항목 회색 "오프라인이에요" | 각 상자 첫 줄 "오프라인이에요", ↻ 꺼짐 |
| 클라우드 계정 0개 | 메뉴엔 자동 두 줄 + 로컬 | `LocalNote` "클라우드 계정이 없어요. 설정 › 계정에서 추가해요" |

**34/40(A12)에 넘기는 구현 메모**
- AIEye의 `menuRows`/`picked`/`choiceTitle`/`canSwitch`는 internal이다. 하나씩 public으로 열지 말고 `EyeModelCard` 옆에 public 뷰 하나(다음 줄의 `EyeModelRoleRow`, 메뉴에서 "모델 관리…" 뺌)를 두고 `docs/api/AIEye.txt`·`docs/MODULES.md`에 이유를 적는다. App은 AIEye를 import할 수 있다.
- `Eye: 판단 모델` 행은 detail(`choiceTitle`)과 메뉴가 모두 AIEye 안 값이라, 메뉴 버튼만 열면 App이 detail을 못 읽는다. 행 전체를 그리는 public 뷰(예 `EyeModelRoleRow(eye:, row:)`: `EyeModelCard`처럼 App의 `LocalRow`를 closure로 받아 title·detail·note·메뉴를 채움)로 하고 이유를 문서에 적는다. `eye.pointer`(Eye: 화면 보고 누르기)와 `eye.step`의 로컬 선택은 둘 다 `EyeEngine.model`(`ModelHub.screenModel`)을 쓰므로, 한쪽에서 바꾸면 `EyeController.shared.objectWillChange`와 `ModelListStore.objectWillChange`를 둘 다 보내 두 줄이 같이 바뀌게 한다.
- 클라우드 탭 상태 구분: `ModelHub.modelListStatus`는 (message, refreshing, hasList)만 주고 `CloudModelCatalog.Failure`는 internal이라 문자열 비교 없이는 signedOut·restricted·unavailable을 못 가른다. `modelListStatus`에 public 상태 값(예 `ModelListState`: `.ok/.reading/.signingIn/.signedOut/.restricted/.stale(checked:)/.empty`)을 더하고 MODULES.md에 이유를 적는다. 주황 detail은 signedOut·restricted에만.
- 판정 "지금 판정:" 줄: (1) `RouteJudging.status`는 `answerer: nil`로 부르므로 "로컬만"을 고르면 지금도 "판정할 AI가 없어요 · 규칙으로 정해요(로컬 모델이 답할 땐 16B 이상이면 그 모델이 판정)"가 나온다. 이 문구가 `.localOnly`의 뜻과 같으니 그대로 둔다. (2) 고정 클라우드가 못 쓰는 상태면 `.unavailable(why)`가 nil로 바뀌어 같은 문구가 나오니, status가 `ModelHub.pick` 결과를 직접 보고 "고른 판정 모델을 못 써요: why · 규칙으로 정해요"를 쓰게 고친다(동작은 그대로, 문구만). (3) `ModelHub.set`은 알림을 안 보내므로 모델 창에서 바꾼 뒤 `AppModel.objectWillChange.send()`(또는 `ModelHub` 쪽 변경 알림)로 열린 AI별 설정 창이 다시 그려지게 한다.
- `LocalBox`에 머리 오른쪽 칸(↻/스피너)과 detail 주황(warn) 인자를 더한다. 기존 호출은 그대로.
- 판정 고정 클라우드 저장 때 effort "low"(받는 모델만). 판정 메뉴의 로컬은 `.localOnly` 한 줄.
- 새 파일 `ModelsCloud.swift`는 `tools/app_files.txt`(G3)와 `tools/tests/run_mode2.sh` stage 8의 swiftc 목록(ModelsRoles/ModelsEngines 옆)에 **반드시** 넣는다: 그 단계가 `LocalModels.swift`를 컴파일하고 `LocalModelsView`가 새 탭을 부르므로 빠지면 빌드가 깨진다.
- 문구는 모두 `L("한국어", "English")`. 시안의 영어 문구가 그대로 기준이다.
- 실기 확인(M11 완료 기준): 모델 창에서 Eye: 판단 모델을 바꾸면 Eye 패널 둘째 줄과 설정 › Eye › 모델 메뉴가 같은 값, 채팅 판정을 바꾸면 AI별 설정 › 메시지 판정의 "지금 판정:" 줄이 같은 값.
- 리뷰(Gemini 두 번, 2026-12-26)에서 반영한 것: AIEye internal 문제와 행 전체 public 뷰, eye.pointer/eye.step 갱신, 판정 로컬 고정·effort·평소/규칙만 note 분리·"지금 판정" 갱신, 메시지 판정 위치 문구, 카탈로그 상태 구분·restricted·탭 열 때 읽기, 성공 시각·로그아웃 이전 목록·사용량 없음이 계정 단위인 점, 목록에 없는 채팅 모델, Gemini vision 아이콘, Claude 생각 수준(low–max = `CloudEffort.all.prefix(5)`), 새 파일 목록.

---

### B. ② 채팅이 창구만 쓰게 (AIChat 안, 동작 그대로)

목표: G8의 AIChat 줄이 0. 모듈은 그대로다.

**B1 `ChatModelAccess` seam**
- AIChat에 protocol 하나를 둔다. Discussion의 closure 다섯 개(`debateAnswer`, `collaborationAnswer`, `workspaceAnswer`, `pictureAnswer`, `localDraw`. Discussion.swift 104~190행, host 연결 662~664행)를 `var models: ChatModelAccess`로 묶는다. 기본값은 `ModelHub`를 부르는 struct다.
- 테스트(mode2.swift, collab_log.swift 등)가 closure를 바꿔 끼우던 곳은 가짜 `ChatModelAccess`로 바꾼다. 기존 테스트의 기대값은 안 바꾼다.
- 왜 먼저인가: 채팅이 모델을 부르는 입구가 하나가 된다. 그 뒤 B2~B7은 그 입구 뒤만 고치면 된다. E단계의 `TurnContext`·`ChatRun`도 이 seam에 붙는다.

**B2 = M10c 판정 모델**
- Route.swift 369~420행의 `RouteJudge.pick` → `ModelHub.pick(.chatJudge, ask)`. `ask.allowed`는 지금의 `permits(room:)` + 로컬 켜짐 여부(427행). `RouteJudging.status`(403~419행)도 같은 pick을 쓴다.
- `RouteJudge.smallWords`/`smallModel` 삭제. `CloudPick.best` 얇은 함수 삭제(Eye가 아직 쓰면 C1 뒤로).
- 테스트: `testRouteJudged` 그대로. 실기: 판정 1번, Settings › 채팅의 "지금 판정:" 문구 같음.

**B3 실행 호출을 창구로**
- `Answerer.ask` 16곳(Attachments 69·98·109, Collaboration 67, ProjectChat 754·944, Peer 485, Route 461, Solo 556, Discussion 106·559 …)을 `models.ask`/`ModelHub.ask`로 바꾼다. `Answerer.Failure` 19곳 → `ModelFailure`(typealias라 이름만).
- `Answerer.wholeAnswer`·`chromeTools`는 창구에 같은 이름으로 연다.
- 한 TODO에 파일 3~4개. 기계적인 바꿈만 한다.

**B4 그림**
- Discussion(ImageEngine 15), Pictures(11), DrawPanel, RemoteChats, ChatWindow: `ImageEngine.chosen/order/preferred/installed/model` → `ModelHub.pick(.imageDraw/.imageEdit)`·`candidates`. `draw` → `ModelHub.draw`. `Pictures.newImages`(398행) → `ModelHub.newPictures`. `paints`(23행) → `info.abilities.contains(.pictures)`.
- DrawPanel의 모델 받기·지우기(`ImageEngine.pull/remove/catalog`, `PictureSettings` 15)는 두 방법 중 하나로 한다. (a) DrawPanel에 남기고 `ModelHub.install/remove`를 연다. (b) "모델 창에서 관리" 버튼으로 바꾼다. 화면이 바뀌는 (b)는 시안 승인이 필요하다. **추천은 (a)**다. 동작이 그대로이기 때문이다.
- 실기: 로컬 그림 1번, 고치기 1번, Codex 그림 1번.

**B5 로컬 모델 질문**
- `Illuminati.` 71곳: `isIt`(23) → `account.isLocal` 또는 `ModelHub.info(account).kind`. `alias`(15)·`isOld`(4)는 옛 채팅 기록의 이름 변환이라 창구의 `ModelHub.displayName(oldID:)`로 연다. `resolve/spec/ready/models/Fit/Need/Free/pin/checks`는 `info/models/chatModel` + 로컬 준비 상태 `ModelHub.localReady(account)`.
- `LocalModel.tier/prompt/fullPrompt/budget`(Solo 12, Debate 3) → `info.tier`, `info.promptBudget`. `LocalChat.encode`(Solo 741·767, Debate 157) → `ModelHub.encodeChat`. `MLXCluster.isPair` → `info.pair`. `LocalHands.enabled` → `info.abilities.contains(.tools)` + 설정. `LocalStats` → 창구의 기록 함수.
- 파일이 많아서 TODO 2개로 나눈다: Solo·Debate·Route / ChatRecords·ChatWindow·Meeting·Peer·나머지.
- 실기: 로컬 모델로 Solo 1번, 회의에 로컬 1명, MLX 두 대 표시(있을 때).

**B6 채팅 창의 모델 고르기**
- CloudModelPicker.swift(CloudModels 6), ChatWindow(CloudModels 7, CloudEffort 4, MLXCluster 5), RemoteChats(CloudModels 5, CloudEffort 5) → `ModelHub.models(for:)`, `chatModel`, `setChatModel`.
- LocalChip.swift(LocalGauge 10, LocalWatch 3) → `ModelHub.localLoad`.
- 실기: 채팅 창에서 계정 모델 바꾸기, iPhone 원격에서 모델 바꾸기, 로컬 칩 표시.

**B7 쿼터·세션·남은 상수**
- AutoPick(Solo.swift 13~)은 채팅에 남긴다. `[.claude, .codex, .gemini].contains` → `isCloud`. 쿼터는 `ModelHub.usage`.
- `NativeSessions.*`(eligible·ask·turnMarker·directory) → `ModelHub.sessions(account)`.
- YouTube → Gemini(Solo.swift 873행) → `abilities.contains(.youtube)`.
- 남은 provider 상수를 하나씩 정리해 G8 AIChat = 0.

**B8 App의 다른 기능 연결도 창구로**
- AssistantApp.swift의 `Answerer.ask` 2곳 → `ModelHub.ask`. ToolHub의 모델 관련 참조도 같이.
- AIWorkspace: `Answerer.chromeTools` → 창구. `LocalAgent.Output`은 D1에서 AIModels로 내려가니 지금은 그대로 둔다.
- AIProjects: `CloudEffort` 1, `LocalServer` 1 → 창구. `NativePermission` 5·`NativeVerdict` 3은 Claude 권한 요청 처리라 AICloud 쪽 지식이다. 값 타입이면 D1에서 AIModels로, 동작이면 창구 함수로. P0-1에서 분류한다.
- AIChatRecords: `NativeSessions.directory` 2, `PictureMade` 3 → 창구.

**B9 잠그기 (가드 변경 승인)**
- G8은 문자열 보간 `\(...)` 안의 코드도 가린다. 0건을 확인할 때 보간 안의 직접 참조는 따로 점검한다([측정 기준](three-part-measure.md) 7절).
- G8의 AIChat·Projects·Workspace·ChatRecords 줄을 경고 → 실패로 바꾼다.
- Answerer를 쓰는 곳이 App 모델 창 말고 없으면 `Answerer`를 internal로 만든다. 그러면 `app/modules/AIRuntime/boundary`의 지금 두 줄(`_ = Answerer.chatDir	chatDir`, `_ = Answerer.launchForTests	launchForTests`)은 "inaccessible"이 아니라 "cannot find" 오류를 내서 S2가 실패한다. 그래서 두 줄을 `_ = Answerer.self	Answerer	hidden` 한 줄로 바꾼다. App 모델 창이 Answerer를 써야 하면 internal로 못 만드니, 그때는 G8로만 막는다.

---

### C. ③ Eye 모으기 (AIEye 모듈)

목표: Eye 코드가 한 모듈에 있고, 모델은 창구로만 받는다.

**C1 EyeCloud 나누기 (먼저: C2가 이 결과를 씀)**
- AIRuntime의 `CloudEye.swift`(504줄)에서 Eye 지식을 AIIntegrations로 옮긴다(C4에서 AIEye로 같이 감).
  - `EyePrompt.swift`(새): `prompt`(180~223행), `parseAll/parse/lines/object/answer`(225~336행), `web`(338~360행), `checkPrompt/reached`(442~475행), `LineFeed`(477~490행), `shrunk`(492~503행), 상수 `marks/most/alone/last/longest/timeout/checkTimeout`. 파싱 결과는 `EyeEngine.Answer` 대신 **`EyeAnswer`(Eye 코어 타입)를 바로** 만든다. 그러면 Eye가 EyeEngine 타입을 쓸 일이 없어진다.
  - `EyeBench.swift`(새): `bench`, `measured`, `tag`, `Tag`, `benchNote`(144~178행). C2a의 `ask.score`를 여기서 만든다.
- 과도기: AIIntegrations는 AIRuntime를 import하지 않으니, AIRuntime에 남는 `EyeCloud.decide/decideStreaming/check`(362~440행)는 Eye 함수를 직접 부를 수 없다. 그래서 이 세 함수는 **프롬프트 문자열과 줄 파서 closure를 인자로 받게** 바꾸고, App(EyeController)이 `EyePrompt`의 함수를 넘긴다. 동작은 같다. 이 세 함수는 C2b에서 없어진다.
- 아직 AIRuntime에 두는 것(A9가 ①로 흡수): `allowed`(33~39행), `supports`(80~90행), `unusable`·`entries`·`excluded`·`key`·`needsCredits`, `pick`·`midModel`(A8이 이미 CloudResolver로 감쌈).
- 테스트: `testEyeCloud`의 파싱 기대값 그대로(입력 → EyeAnswer. 기대값 타입만 바뀜), `testEyeCloudCLI`(fake_claude.py) 그대로. `tools/tests/eye.swift`의 import 수정.

**C2a = M10d Eye 고르기를 창구로 (아직 App 안)**
- `EyeController.cloudPick()`(EyeApp.swift 328~345행) → `ModelHub.pick(.eyeStep, ask)`. `ask.need = [.vision, .ephemeral]`, `ask.allowed` = `EyeConsent` + 화면 권한(지금 `EyeCloud.allowed`의 기능 쪽 판단), `ask.score` = `EyeBench`, `ask.skip` = `broken`. 결과 `.unavailable(why)`는 지금의 "고른 모델 못 씀 → 멈춤", `.picked(_, note)`의 note는 `switched` 문구(533~539행)가 된다.
- `EyeModelChoice`(116~145행) 삭제 → `ModelChoice`. `eyeBrain` 값은 `ModelStore.migrate` 방식으로 `eye.step`에 한 번 옮기고 키는 남긴다. 값 대응: `auto` → `.auto(.small)`, `accurate` → `.auto(.medium)`, `cloud:<id>|<model>` → `.fixed(.cloud(id, model, effort: "low"))`(지금 339~344행이 effort "low" 고정), `local` → `.localOnly`.
- EyeModelSettings.swift 62~92행 메뉴 행 → `ModelHub.candidates(.eyeStep, ask)` + `EyeBench` 문구.
- `selectCloud`·`cloudFailed`·`cloudUnavailable`·`verifyBlocked`의 동작(고정 선택은 대체 0, Auto는 다시 고름, credits → 회색)은 그대로.
- 테스트: `testEyeModelChoice` 그대로. 새 테스트: `eyeBrain` 4종 → 같은 선택과 같은 `ModelPick`.

**C2b Eye 실행을 창구로**
- `LocalEyeBrain`(30~115행)은 `ModelHub.screenSession(eye.pointer 모델)` 위에서 Eye 타입으로 바꾸는 일만 남긴다.
- `decideCloud`(546~561행)·`verifyCloud`(563~580행): `ModelHub.stream(ref, request)`·`ask(ref, request)` + `EyePrompt`. `request.ephemeral = true`, 그림은 `request.images`. `EyeCloud.decide/decideStreaming/check`와 `Answerer.chatDir` 사용(397행)이 없어진다.
- `EyeCheck.swift`(67줄, 고정 화면 채점)는 이 단계에서 AIRuntime에 둔다. AIIntegrations는 AIRuntime를 직접 import할 수 없어서(graph의 `AIRuntime*`은 인터페이스만) 옮기면 `ModelHub.screenSession`을 못 부른다. C4에서 AIEye(AIRuntime import 가능)로 옮기면서 `EyeEngine` 호출을 `screenSession`으로 바꾼다.
- 테스트: `testEyeCloud`, `testEyeCloudCLI`, `testEyeRecovery` 그대로. 실기: 빠름·정확·고정·로컬 각 1번.
- 끝나면 G8의 `app/macos/Eye*.swift` = 0, AIRuntime의 `CloudEye.swift`에는 A9로 흡수할 일반 부분만 남는다(A9가 먼저 끝났으면 파일 삭제).

**C3 EyeController를 App 밖으로 꺼낼 seam**
- `EyeController`가 AppModel에서 직접 읽는 것(P0-1에서 목록. 예상: 계정 목록, 사용량, Eye 설정 값, 채팅 기록 `record`, `chatBusy`, 승인 카드)을 protocol `EyeAppLink`로 묶는다. App이 구현한다.
- `EyeRunHost`의 App 쪽 구현은 그대로 두되, 남은 App 의존을 `EyeAppLink` 하나로 줄인다.
- 완료: `EyeApp.swift` 1~795행이 `EyeAppLink`, `ModelHub`, Eye 코어 타입, AppKit만 쓴다(rg로 확인).

**C4 AIEye 모듈 만들기 (새 모듈·graph 변경: 승인 필요)**
- `zsh tools/new_module.sh AIEye`. `dependencies`: AIAccounts AILocalization AIModels AIRuntime.
- 옮기는 파일(git mv, 내용 변경 없이 접근 수준만): AIIntegrations의 `Eye*.swift` 17개, `MacControl.swift`, `MacElements.swift`, C1의 `EyePrompt.swift`·`EyeBench.swift`, C3의 `EyeAppLink`. AIRuntime의 `EyeCheck.swift`도 AIEye로 옮기고 `EyeEngine` 직접 호출을 `ModelHub.screenSession`으로 바꾼다.
- public으로 열 이름은 지금 AIIntegrations가 App에 연 Eye·MacControl 이름 그대로다(`docs/api/AIIntegrations.txt`에서 옮겨 `docs/api/AIEye.txt`로). 새로 여는 이름은 P0-1 측정 목록 안에서만.
- App 쪽: ToolHub·Settings·AISettingsGrid·RunConditionsApp·EyeApp의 `import AIIntegrations` 중 Eye·MacControl용은 `import AIEye`로.
- `tools/module_graph.txt`에 AIEye 줄, `tools/tests/eye_contract.swift`, `app/modules/AIEye/boundary`(예: `_ = EyeRun.loop	loop`처럼 internal 확인 2~3줄), MODULES.md "### AIEye" 절, AGENTS.md Module rules에 한 줄(G6: 2,000자 이내 유지), `tools/test_map.txt`.
- 테스트 파일 `eye.swift`, `eye_intent.swift`, `mac_hands.swift`, `mac_elements.swift`, `failure_recovery.swift`의 import 수정.
- 완료: 빌드, 전체 테스트, check_modules(slow 포함), size guard(EyeRun.swift 1,499줄이라 1,500 cap 바로 아래. 옮기면서 줄이 늘면 안 됨).

**C5 App의 Eye 파일을 AIEye로**
- `EyeApp.swift`의 `LocalEyeBrain`·`EyeController`(1~795행) → `AIEye/EyeController.swift`, `EyePanel`·`EyeWindow`(798~1186행) → `AIEye/EyePanel.swift`, `EyeModelSettings.swift`(EyeConsent, EyeMenuRow, EyeModelMenu, EyeModelCard) → `AIEye/EyeModelMenu.swift`, `EyeOverlay.swift` → `AIEye/EyeOverlay.swift`.
- App에 남는 것: 시작할 때 `EyeController.shared`에 `EyeAppLink` 꽂기, 메뉴·단축키(main.swift 8곳), Settings의 Eye 탭에 `EyeModelCard` 넣기(2곳). `tools/app_files.txt`에서 Eye 3파일 줄 삭제.
- 완료: App의 `Eye*.swift` 0개. 실기: 패널 열기, 목표 1번(클라우드), 로컬 1번, 음성 1번, Mac 도구로 채팅에서 mac_click 1번.

**C6 잠그기 (가드 변경 승인)**: G8의 Eye 범위를 `app/modules/AIEye`로 바꾸고 실패로.
B9와 같이 Eye의 문자열 보간 안에 남은 직접 참조도 따로 확인한다.

**C7 (조건부, 계획 대상 아님)** Helpers/Eye.app: H probe 결과(TCC 분리, 서명 유지)가 나오면 따로 계획한다. AIEye 모듈이 있으면 helper는 그 모듈을 그대로 링크하면 돼서 이 계획과 충돌하지 않는다.

---

### D. ① 모듈 분리 (AICloud·AILocal, 재측정 GO일 때만)

**D0 재측정 → GO/NO-GO (승인)**: B·C가 끝나면 기능 쪽 직접 참조가 0이라, M7 숫자는 AIRuntime 내부 결합만 남는다. GO 기준은 `docs/MODEL_HUB_PLAN.md` M7과 같다(방향마다 새 public 30개 이하, cloud↔local 직접 호출 없음).
- 결과(2026-12-26, HEAD e05d8a0): **NO-GO**. common→cloud 89(30 초과), local→cloud 직접 1(`CloudEffort.title`). 36~39/40은 아래 "NO-GO일 때"를 따른다. 파일 목록: [three-part-measure.md](three-part-measure.md) "D0 재측정".

**D1 실행 계약 값을 AIModels로 (AIModels 약속 변경: 승인)**
- `RunConditions`(Answerer.swift 77~128행), `DebateCancellation`(Cancellation.swift) → `RunCancellation`, `AnswerProgress`·`AgentProgress`(822~858행) → `RunProgress`, `Answerer.Failure` → `ModelFailure`, `AIUsage`·`UsageWindow`(Usage.swift 7~45행), `LocalAgent.Output`, `ToolHome`(6~16행, 확인 필요)를 옮긴다.
- 취소 토큰 먼저: 지금 `DebateCancellation`은 `Process` 배열을 갖고 `cancel()`에서 끝낸다(Cancellation.swift 6~30행). AIModels로 내리기 전에 "취소될 때 부를 closure 등록(`onCancel`) + 해제" 방식으로 바꾸고, `attach(_ process:)`는 AIRuntime의 static 함수(`ProcessCancel.attach(process, to: token)`)로 옮긴다. `attach`를 부르는 곳 수는 P0-1에서 센다.
- `RunConditions`는 그대로 못 내린다. 필드가 `LocalModel.Tier`·`LocalHands.Tools`(`hands`), `SteerChannel`(`steering`), `NativePermission`·`NativeVerdict`(`permission`), `ScreenTools`, `Folders`, `DebateCancellation`을 직접 쓴다(Answerer.swift 77~128행). 그래서 D1을 둘로 나눈다. **D1a**: 취소 토큰을 closure 방식으로 바꾸고, 필드마다 값 타입이면 AIModels로 같이 내리고(`LocalModel.Tier` → `ModelTier`, 값이면 `NativePermission`·`NativeVerdict`), 프로세스·세션을 잡는 것(`SteerChannel`, `LocalHands.Tools`, `ScreenTools`)은 AIModels의 작은 protocol로 바꿔 AICloud·AILocal이 구현하게 한다. protocol로 못 바꾸는 것이 남으면 그 필드를 `RunConditions`에서 빼서 AIRuntime의 `RunHooks`로 옮기고 `ModelRequest`가 둘을 같이 담는다. **D1b**: 그 뒤 타입 이동.
- AIRuntime에 `public typealias DebateCancellation = RunCancellation` 등을 남긴다. 그래서 AIProjects(55곳)·AIChat(44곳)은 이 TODO에서 안 고친다. typealias 정리는 E단계 뒤 별도.
- AGENTS.md·MODULES.md의 AIModels 설명: "모델 목록·role·선택값·실행 계약 값. 프로세스·네트워크 없음".
- 36b/40(D1b) 결과(2026-12-26, HEAD 81fce56): D0 재측정 "결정: NO-GO"라 할 일 없음. 타입 이동·typealias·AIModels 설명 변경은 하지 않았다(AICloud·AILocal 모듈이 없어 공용 계약을 AIModels로 내릴 이유가 없다).

D2·D3는 각자 자기 모듈의 `module_graph.txt` 줄, AIRuntime 줄의 새 의존, `dependencies`, `module_guard.sha256`을 그 TODO에서 같이 바꾼다. 그래야 그 TODO의 빌드와 G1이 통과한다. D4는 ②·③ 줄 정리와 최종 확인만 한다.

**D2 AILocal 모듈 (새 모듈: 승인)**: Local, LocalAgent, LocalAgentTools, LocalGauge, LocalHands, LocalServer, LocalStorage, LocalTuning, LocalWeb, MLXCluster, ImageEngine, EyeEngine, PictureSettings, ModelSources, Illuminati, Zstd, LocalResolver, LocalScreenSession (약 7.7k줄).
- 37/40(D2) 결과(2026-12-26, HEAD 60c53f9): D0 재측정 "결정: NO-GO"라 할 일 없음. AILocal 모듈·graph·dependencies·guard hash·contract·문서는 바꾸지 않았다(로컬 파일은 36/40의 AIRuntime `Local*` 접두사로 정리됨).

**D3 AICloud 모듈 (새 모듈: 승인)**: CLIAdapter·ClaudeCLI·CodexCLI·GeminiCLI, CloudModels, CloudModelCatalog, CloudPick 잔여, CloudResolver, CodexAppServer, NativeSessions, Steering, 쿼터 읽기(Usage.swift의 CodexUsage·ClaudeUsage·GeminiUsage) (약 3k줄).
- 38/40(D3) 결과(2026-12-26, HEAD fae4af1): D0 재측정 "결정: NO-GO"라 할 일 없음. AICloud 모듈·graph·dependencies·guard hash·contract·문서는 바꾸지 않았다(클라우드 파일은 36/40의 AIRuntime `CLI*`·`Cloud*` 접두사로 정리됨).

**D4 AIRuntime = 창구만**: ModelHub, Answerer(internal), TokenUsage·TokenSync, 등록. 남은 graph·dependencies(②·③ 줄)·guard hash를 2.2절과 같게 맞춘다. 확인: `docs/api/AIRuntime.txt`(S1)에 AICloud·AILocal 타입 이름이 없고, ②·③의 `dependencies`에 `AICloud*`·`AILocal*`이 필요 없다(2.3 규칙). G8은 남긴다(P0-2).
- 39/40(D4) 결과(2026-12-26, HEAD 1d3ae28): D0 재측정 "결정: NO-GO"라 graph·dependencies·guard hash는 바꾸지 않았다. T1~T8 기계 확인(T1은 대체안)은 [three-part-measure.md](three-part-measure.md) "최종" 절에 있다.

**D5 문서**: MODULES.md 모듈 지도·그래프, AGENTS.md Module rules, `docs/api/*.txt`, PERF_BASELINE 방식으로 앱 시작 시간 비교.

- 40/40(D5) 결과(2026-12-26, HEAD 82befd0): MODULES.md 지도(AIRuntime·AIModels 줄, AIAccounts·AIModels 파일 목록)와 AGENTS.md Module rules(AIRuntime = ModelHub, 1,998자)를 코드에 맞췄다. `docs/api/*.txt`는 S1 통과로 그대로. 시작 객체까지의 시간은 전환 전과 같다(PERF_BASELINE.md §9, probe 80.9 → 80.8 ms; 설치본 전체 시작은 미측정).
- E단계 뒤 별도 TODO 후보 "옛 이름 정리"(기능 동작 무관): AIRuntime의 `RunCancellation = DebateCancellation`(옛 이름 266곳, 새 이름 36곳), `RunProgress = AnswerProgress`(41곳·25곳), `Answerer.Failure = ModelFailure`(internal), ModelHubPictures·ModelHubLocal의 창구 이름 typealias(`PictureModel`, `PictureOptions`, `PictureOrder`, `ModelCatalogEntry`, `AnswerStats`, `LocalFit*`, `LocalPressure`, `PeerMemory`)와 `ImageEngine.Picture`·`PictureMade`. 옛 이름 쪽을 새 이름으로 바꾸고 typealias를 지운다. public 이름이 바뀌므로 `docs/api` 갱신.

**D6 (선택)** `AIRuntime` → `AIModelHub` 이름 바꾸기. import만 바뀌는 큰 diff다. 사용자가 원할 때만.

**NO-GO일 때**: 모듈은 안 만든다. 하위 폴더는 쓰지 않는다(빌드가 `app/modules/<M>/*.swift`만 읽음). 파일 이름 접두사(`Cloud*`, `Local*`, `CLI*`)로만 정리한다. T2는 graph 대신 G8 이름 규칙이 계속 지킨다. T1을 빼면 나머지 목표는 그대로 참이다.

---

### E. ② 채팅 내부 정리 (B 뒤, 별도 계획 문서 먼저)

모델 접근과는 별개로, 채팅 묶음이 계속 커지지 않게 하는 일이다. ChatView 분리, TurnContext, Discussion 3분할, ChatRun이다. 자세한 계획과 약 30분 TODO 표: [AICHAT_INTERNAL_PLAN.md](AICHAT_INTERNAL_PLAN.md)(41/40, 2026-12-26). 사용자 결정(2026-12-25)으로 승인 카드 없이 진행하고, 가드 변경(E2)·판정(E6)은 그 문서의 기준대로 한다. E4의 "ChatStore"는 이미 있는 public `enum ChatStore`와 겹쳐 `ConversationStore`로 부른다.

| # | 내용 | 위험 |
|---|---|---|
| E1 | ChatView(ChatWindow.swift, 약 3,260줄) 하위 View로 나누기 | 낮음 |
| E2 | 규칙: 새 기능을 `extension Discussion`으로 만들지 않기 (G4 목록에 Discussion 신규 파일 금지 줄) | 낮음 (가드: 승인) |
| E3 | `TurnContext` 값: `active*` 변수를 struct로 묶어 인자로 넘기기. B1의 `ChatModelAccess`가 여기 들어감 | 높음 |
| E4 | Discussion을 ChatStore / ChatNavigation / RunScheduler로 (Discussion은 facade) | 중간 |
| E5 | 실행 방식을 `ChatRun` protocol로: Meeting → Debate·Vote → Delegate → Solo·Goal | 높음 |
| E6 | 재측정 → Knowledge 묶음 `AIKnowledge` GO/NO-GO | 승인 |

E6 결과(HEAD 2d9f66be): **NO-GO** — K2 새 public 96(기준 30), K1·K4·K5·K6도 실패. `docs/aichat-split-measure.md` "재측정 (E6, …)".

---

## 4. TODO 분할 (약 30분 단위)

| # | TODO | 의존 | 승인 |
|---|---|---|---|
| 1 | P0-1 측정 문서 + 스크립트 | – | – |
| 2 | P0-2 G8 경고 검사 | 1 | **가드 변경** |
| 3 | A1 ProviderTraits + AIRuntime 교체 | 1 | – |
| 4 | A2a AIChat trait 교체 (Solo·Route·Debate·Peer) | 3 | – |
| 5 | A2b AIChat 나머지 + App trait 교체 | 3 | – |
| 6 | A3 CLIAdapter + ClaudeCLI (인자 비교 테스트) | 3 | – |
| 7 | A4 CodexCLI (+ newPictures) | 6 | – |
| 8 | A5 GeminiCLI (+ newPictures) | 6 | – |
| 9 | A6 CloudModels 정리, 옛 switch 삭제, promptNotes | 7, 8 | – |
| 10 | A7 AIModels 값 타입 + 저장 형식 호환 테스트 | 3 | – |
| 11 | A8 ModelHub.pick + CloudResolver·LocalResolver | 10 | – |
| 12 | A9 ModelHub 목록·수준 (models/info/candidates/usage/localLoad) | 11 | – |
| 13 | A10 ModelHub 실행 (ask/stream/encodeChat/draw/newPictures/sessions/screenSession) | 9, 12 | – |
| 14 | B1 ChatModelAccess seam | 13 | – |
| 15 | B2 판정 모델 → chat.judge | 14 | – |
| 16 | B3a Answerer.ask → 창구 (Attachments·Collaboration·Peer·Route) | 14 | – |
| 17 | B3b Answerer.ask → 창구 (ProjectChat·Solo·Discussion·나머지) | 16 | – |
| 18 | B4 그림 → 창구 | 14 | – |
| 19 | B5a 로컬 질문 (Solo·Debate·Route) | 14 | – |
| 20 | B5b 로컬 질문 (ChatRecords·ChatWindow·Meeting·Peer·나머지) | 19 | – |
| 21 | B6 채팅 창 모델 고르기 + 로컬 칩 | 14 | – |
| 22 | B7 쿼터·세션·남은 상수 → G8 AIChat 0 | 15~21 | – |
| 23 | B8 App 기능 연결·Workspace·Projects → 창구 | 13 | – |
| 24 | B9 AIChat 잠금 + Answerer internal | 22, 23 | **가드 변경** |
| 25 | C1 EyeCloud 나누기 (EyePrompt·EyeBench, 과도기 인자) | 3 | – |
| 26 | C2a Eye 고르기 → eye.step + eyeBrain 이전 + 메뉴 | 11, 12, 25 | – |
| 27 | C2b Eye 실행 → screenSession·stream, EyeCheck 이동 | 13, 26 | – |
| 28 | C3 EyeAppLink seam | 27 | – |
| 29 | C4 AIEye 모듈 + 파일 이동 | 28 | **새 모듈·graph** |
| 30 | C5a EyeController·LocalEyeBrain → AIEye | 29 | – |
| 31 | C5b EyePanel·EyeModelMenu·EyeOverlay → AIEye, App 정리 | 30 | – |
| 32 | C6 Eye 잠금 | 31 | **가드 변경** |
| 33 | A11 모델 창 클라우드 시안 | 12 | **시안 승인** |
| 34 | A12 모델 창 클라우드 구현 | 33, 26 | – |
| 35 | D0 재측정 → GO/NO-GO | 24, 32 | **판단 승인** |
| 36 | D1a 취소 토큰 closure 방식 + RunConditions 의존 분리 | 35 | **AIModels 약속 변경** |
| 36b | D1b 실행 계약 값 → AIModels 이동 | 36 | – |
| 37 | D2 AILocal | 36b | **새 모듈** |
| 38 | D3 AICloud | 36b | **새 모듈** |
| 39 | D4 AIRuntime 창구만 + graph 최종 | 37, 38 | **graph 변경** |
| 40 | D5 문서·시작 시간 | 39 | – |
| 41+ | E단계 (별도 계획 문서 승인 뒤) | 24 | **계획 승인** |

- B(14~24)와 C(25~32)는 건드리는 파일이 거의 겹치지 않아서 병렬로 돌릴 수 있다. 겹치는 곳: `tools/tests/mode2.swift`(테스트 등록), `docs/api/AIRuntime.txt`. 둘 다 돌리면 이 두 파일은 나중에 끝나는 쪽이 rebase한다.
- 승인이 필요한 TODO는 11개다(2, 24, 29, 32, 33, 35, 36, 37, 38, 39, 41). 이 TODO들은 `ask_first`로 만든다.

### 4.1 모든 TODO 공통 완료 기준
- 빌드(`zsh tools/build_app.sh` 또는 AGENTS.md의 빌드), `zsh tools/tests/run_mode2.sh` 전체 통과, `zsh tools/check_modules.sh`(slow 포함) 통과, size guard 통과.
- public 이름이 바뀌면 `docs/api/<Module>.txt` 갱신 + MODULES.md에 이유 한 줄.
- G8 개수가 늘지 않음(줄어든 수를 commit 메시지에).
- 동작 변화 0: 기존 테스트 기대값을 바꾸지 않는다. 바꿔야 하면 멈추고 이유를 적는다.
- commit·push까지.

---

## 5. 실기 확인 표 (단계 끝마다 해당 줄만)

| 확인 | A3~A6 | A8~A10 | B | C | D |
|---|---|---|---|---|---|
| Claude·ChatGPT·Gemini Solo 답 + 세션 이어 답 | ● | | ● | | ● |
| 그림 첨부 답 (Gemini 파일 복사 경로) | ● | | ● | | ● |
| Claude steering 1번 | ● | | | | ● |
| 채팅 판정 1번, Settings "지금 판정" 문구 | | ● | ● | | ● |
| 로컬 모델 Solo, 회의에 로컬 1명 | | ● | ● | | ● |
| 로컬 그림·고치기, Codex 그림 | | ● | ● | | ● |
| iPhone 원격에서 모델 바꾸기 | | | ● | | ● |
| Eye 빠름·정확·고정·로컬 각 1번 | | ● | | ● | ● |
| Eye 음성 목표 1번, 패널 모델 메뉴 = 설정 메뉴 | | | | ● | ● |
| 채팅에서 mac_click 1번 (MacControl 이동 확인) | | | | ● | ● |
| 앱 시작 시간 (PERF_BASELINE 방식) | | | | | ● |

실기 확인은 테스트 계정·격리된 데이터 폴더에서 한다(AGENTS.md "tests and previews are isolated"). 실제 계정 메타데이터를 쓰는 확인은 사용자 Mac에서 사용자가 한다.

---

## 6. 위험과 대비

| 위험 | 어디서 | 대비 |
|---|---|---|
| Eye 고정 선택이 다른 계정으로 넘어감 (개인정보) | A8, C2a | `pick`의 fixed → `.unavailable(why)` 테스트, Enterprise 제외 테스트를 A8에서 먼저 고정 |
| CLI 인자 순서 깨짐 | A3~A5 | 같은 `CLICall`로 옛/새 인자 배열 비교 테스트 (docs/MODEL_HUB_PLAN.md M9) |
| 채팅 실행 핵심 회귀 | B3, B5 | 기계적 바꿈만, 파일 3~4개씩, 테스트 기대값 고정, Solo·회의·Goal 실기 |
| 옛 앱이 새 models.json을 읽음 | A7 | 새 필드 없음, 값 형식만 확장, 옛 디코더 테스트 |
| UI 채팅과 같은 파일 충돌 | B4~B6, C5 | 지금 UI 채팅이 끝난 뒤 시작. 시작 때 줄 번호 다시 확인 |
| EyeRun.swift 1,500줄 cap | C4 | 이동 시 내용 변경 금지. 늘어야 하면 먼저 파일 나누기 TODO |
| AIEye 측정이 NO-GO | C4 | C1~C3는 그대로 가치가 있다(App의 Eye가 창구만 씀). 모듈 대신 AIIntegrations 안 `Eye*` 파일 이름 그대로 + G8 |
| 취소 토큰을 내릴 때 회귀 | D1 | Process 대신 closure 등록으로 바꾸는 걸 먼저 별도 commit으로, 취소 테스트(회의 중 취소, 자식 토큰) 그대로 통과 확인 뒤 이동 |
| 모듈 비율(S3) | C4, D2, D3 | App의 Eye 파일이 모듈로 들어가면 전체 모듈 줄이 늘어 AIChat 비율은 내려간다. 새 모듈마다 25% 아래인지, 파일 1,500줄 아래인지 매 TODO에서 확인 |
| AICloud/AILocal NO-GO | D0 | 폴더 정리 + G8 이름 규칙으로 T2 유지 |
| typealias가 오래 남음 | D1 | E단계 뒤 "옛 이름 정리" TODO 하나 (기능 동작 무관) |

---

## 7. 확인 안 한 것 / 가정

- 1.2절 숫자는 단어 일치라 주석·문자열이 섞였다. 특히 provider 상수 약 200은 `~/.claude` 같은 경로를 포함한다. P0-1에서 코드만 다시 센다.
- `EyeController`가 AppModel에서 읽는 이름 수(C3 seam 크기): 3개(`accounts`, `latestUsage`, `updater`), App closure 5개(three-part-measure 4절). C3은 TODO 1개로 끝났다(28/40).
- `Illuminati.*` 71곳 중 창구 함수로 바뀌는 비율은 추정이다. `alias/isOld`(옛 기록 이름)는 창구에 두는 게 맞는지 B5에서 다시 판단한다.
- `ToolHome`을 D1에서 AIModels로 보낼지는 그 쓰임(App 3곳)을 안 읽었다.
- LocalAgent·LocalWeb(로컬 모델이 도구로 답하는 부분)는 AILocal로 분류했다. SearXNG를 쓰는 비서(AIAssistant 1곳)가 걸리는지는 D0 측정에서 본다.
- Answerer 약 600줄, AICloud 약 3k·AILocal 약 7.7k줄은 파일 줄 수를 더한 추정이다.
- 이 문서의 줄 번호는 HEAD 43c7612 기준이다. 17e9ed3(사이드바 pin, Settings 탭)이 ChatWindow·Discussion·ProjectChat·Attachments·SettingsWindow를 고쳤다.
