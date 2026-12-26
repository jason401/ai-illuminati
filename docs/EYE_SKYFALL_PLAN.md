# Eye 개선 계획: josh Skyfall · Gemma Skyfall 수준까지 (모듈화 이후)

상태: **계획만.** 코드는 아직 안 바꿨다. 작성 2026-12-26, 기준 코드 `e11f21f`(main).
비교 대상: [joshdeanski/skyfall](https://github.com/joshdeanski/skyfall) `67a158f`(이하 josh),
[PycKamil/skyfall](https://github.com/PycKamil/skyfall) `56bf19c`(이하 Gemma). 두 저장소는 코드만 읽었고 빌드·실행은 안 했다.
이 문서 하나만 읽고 다른 Mac에서 이어서 일할 수 있게 썼다. 이 Mac의 채팅 폴더에만 있던 분석·벤치 결과도 필요한 숫자는 여기에 옮겼다.

그림: [모듈별 자리](images/eye-plan-modules.svg) · [순서](images/eye-plan-order.svg)

---

## 목차

0. 다른 기기에서 시작하기
1. 왜 이 계획인가: 격차 요약
2. 목표 수치와 지킬 것
3. 모듈화가 계획에 주는 제약 (코드 사실)
4. 구조: 각 단계가 들어갈 자리
5. 순서와 병렬 줄기
6. 단계별 상세 (P, 0, 1a, 1b, 2, 3, 4, 5, 6, 7)
7. TODO 전체 표 (선행·완료 기준)
8. 사용자가 정할 것
9. 위험과 확인할 것
10. 부록: 참고 숫자·비교 대상 코드 위치

---

## 0. 다른 기기에서 시작하기

### 0.1 준비

```sh
git pull                                   # 이 문서가 있는 main
zsh tools/setup_dev.sh                     # pre-commit hook(모듈 검사) 설치, 한 번만
mkdir -p /tmp/skyfall && cd /tmp/skyfall   # 비교 대상은 저장소 밖에 둔다
git clone https://github.com/joshdeanski/skyfall.git josh && git -C josh checkout 67a158f
git clone https://github.com/PycKamil/skyfall.git kamil && git -C kamil checkout 56bf19c
```

- 비교 대상 저장소는 **이 프로젝트 안에 복사하지 않는다**(남의 코드, 라이선스). 읽고 방식만 가져온다.
- Gemma Skyfall과 공개 개조 모델(단계 6-5)은 **macOS 27**이 필요하다. 원래 Mac(MacBook Pro M3 Pro)은 Darwin 27.3이다.
- Claude·ChatGPT 구독 계정이 필요하다. 유료 API는 쓰지 않는다(프로젝트 조건).

### 0.2 읽는 순서

1. 이 문서 1~5절(왜·무엇·어디).
2. `AGENTS.md` "Module rules", `docs/MODULES.md` "Rules"·"Guards".
3. `docs/eye-cli-resident.md`: CLI 상주를 이미 재 본 결과. 단계 1b·2-3의 전제다.
4. `docs/EYE.md`: **일부 낡았다**(옛 Observe/Execute 2모드 설명). P4에서 고친다. 지금은 코드가 기준이다.
5. 일할 단계의 6절 표와 7절 TODO 줄.

### 0.3 일하는 규칙 (이 계획에 특히 걸리는 것)

| 규칙 | 근거 | 이 계획에서 |
|---|---|---|
| 파일 1,500줄 상한, 넘으면 검사 실패. 상한을 올리는 건 guard 변경이라 사용자 승인 | `tools/size_limits.txt` | `EyeRun.swift`가 **1,499줄**. P1~P3 전에는 여기에 한 줄도 못 더한다 |
| AIEye는 모델에 **ModelHub로만** 닿는다. `Answerer`·`EyeEngine`·provider 상수(`.claude` 등)를 쓰면 실패 | `tools/model_access.txt`, 테스트 G8 | 상주·spare·빠른 반환은 AIRuntime에 만든다. Eye는 "Claude냐"를 묻지 않고 `info.kind`/abilities로 판단 |
| 새 `public` 이름마다 `docs/MODULES.md`에 이유, 그다음 `zsh tools/check_modules.sh snapshot`으로 `docs/api/<Module>.txt` 갱신(S1 검사) | AGENTS.md, `tools/check_modules.sh` | ScreenCloudCall, score/yesNo, MacControl 새 함수 |
| 다른 모듈 타입의 `extension`에 로직 금지, 새 모듈·그래프 변경은 승인 | AGENTS.md | 새 모듈 안 만든다. AIEye·AIRuntime·AIModels 안에서 끝낸다 |
| 테스트·미리보기는 실제 앱 데이터와 격리(`mktemp -d`, `AI_ILLUMINATI_TEST_HOME`) | AGENTS.md | EyeTrace·40과제 실행기·replay 전부 임시 홈 |
| 빠른 테스트: `zsh tools/tests/run_mode2.sh --affected <paths>`, 커밋 전 전체 `test`. **자동 테스트(--affected·전체)에는 합성 기록과 fake CLI만.** 실제 화면 기록·구독 CLI를 쓰는 replay·40과제는 별도 이름의 명시적 명령으로만 | AGENTS.md(테스트 격리) | 걸리는 테스트: testEye, testEyeCloudCLI, testEyeRecovery, testEyeIntent, testMacHands, testMacElements, testClaudeCLI(golden) |
| TODO는 약 30분 단위. 시간·시도 횟수로 멈추는 조건은 넣지 않는다. 시작한 TODO는 commit·push까지 | 사용자 규칙(todo-authoring) | 7절 표가 그 단위다 |
| UI 채팅과 충돌 | 2026-12-26 기준 다른 채팅이 Eye UI를 고치는 중 | `EyePanel`·`EyeOverlay`·`EyeModelMenu`·App 설정 화면을 건드리는 TODO(T0.1의 토글, T2.6)는 그 작업이 끝난 뒤 |

### 0.4 첫 작업 추천

**P1 → P2 → P3** 를 먼저 하고, 동시에 **줄기 C**(T4.2, T5.4, T3.11: MacControl/MacElements)와 **줄기 D**(T0.5, T0.10: tools)를 시작한다. 둘은 EyeRun과 파일이 겹치지 않는다.

---

## 1. 왜 이 계획인가: 격차 요약

**결론:** 기능 6개를 들여오는 걸로는 안 된다. 차이는 네 층에 걸쳐 있다. (1) 모델을 부르는 방식과 기억 (2) 모델에게 주는 행동 종류 (3) 실패를 처리하는 코드의 양 (4) 검증 체계.

### 1.1 규모

| | Eye | josh | Gemma |
|---|---:|---:|---:|
| 앱 코드 | 약 7.3천 줄(분석 당시) → 지금 AIEye 9,488줄 | 약 2.8만 줄 | 약 4.8만 줄 |
| 테스트 | 약 390 검사 | 369 | 944 |

줄 수 자체는 목표가 아니다. josh의 2.8만 줄은 실제로 겪은 실패를 몇 달 동안 하나씩 막아 온 결과다. 따라 할 것은 **구조**다: 판단은 순수 코드로 떼어 테스트하고, 실패는 재생 과제로 남기고, 모델 호출은 한 창구로 모은다.

### 1.2 층별 비교 (코드에서 판단, 측정값 아님)

| 층 | Eye | josh | Gemma | 격차 |
|---|---|---|---|---|
| 호출·기억 | 걸음마다 1회용 CLI. 기억은 "Done so far: a; b" 한 줄과 직전 결과(`EyeGoalState.told`) | 작업당 프로세스 1개 + 예비 1개, 최근 화면 3장·행동과 결과·`remember`·앱 노트 | 엔진 상주, prefix prefill 캐시, 단계 기록 | 큼 |
| 행동 종류 | 동사 17개, 0~1000 좌표, 답당 최대 4줄 | computer-use 이름(CLI에선 `CALL name {json}` 텍스트 줄), menu·open·place_window·look·expect·done shows·hand_over·hover·세 번 클릭·⌘클릭, 답당 12줄 | 닫힌 메뉴 AXPress, 스위치 상태 읽기, keymap.json | 큼 |
| 화면 | 전체 화면 ≤1280 px, 번호표 ≤60 | 작업 창이 작으면 창만 crop 확대 | AX 글자 51개 + 3묶음 더, Chrome `AXEnhancedUserInterface` | 중~큼 |
| 실행 | AXPress 우선, 아니면 CGEvent, Unicode 입력, 120 ms 조용하면 진행 | 클릭마다 반응 확인 ≤1.2 s, 글자별 실제 키, 140 ms 안정·최대 1.5 s | AXPress, 덮인 창 거부, AX 알림 80 ms | 중 |
| 진행 제어·복구 | 재시도 3번(`EyeRecovery.limit`), 반복은 "직전과 같은 입력"만 | deadEnd·goingRound·lookFirst·coversAll·끼어들기·`<invoke>` 복구 | 무변화 차단, 마지막 단계 무변화면 완료 거부 | 큼 |
| 규칙 | `EyeIntent` 428줄 | (Jev 유료) | Grammar 421 + AppWords 587 + AppIndex 459 + keymap + 정정 + 스위치 + 닫힌 메뉴 | Gemma 대비 큼 |
| 검증 | 정지 화면 20문제, 브라우저 6과제 | `-pilotReplay` 재생, 실제 사이트 95과제, 실계정 48과제 | 가짜 앱 52과제, 단일 판단 660개 | 큼 |
| 안전 | 행동 직전 대상 재확인(pid·위치·라벨), 위험 카드, 민감 앱 매번 | 3초 카운트다운 | 취소 불가 = 실제 클릭·키만 | **Eye가 나음** |
| 구독·한국어 | Claude+ChatGPT 구독, Auto 순서, 한국어 음성·규칙 | Claude Code만, `click_on`·`expect`·`look`·`hand_over`는 Jev 키가 있어야 켜짐 | 클라우드 없음 | **Eye가 나음** |

검증의 무게는 다르다. josh 37/48은 실제 앱·계정이다. Gemma 51/52는 가짜 앱이고 everyday 11건 중 10건은 규칙이 맞혔다. Gemma에서 검증된 건 주로 단일 판단 속도와 정확도다.

### 1.3 앞 분석에서 고친 것 (계획의 전제)

1. **"걸음마다 새 프로세스가 가장 큰 원인"은 과장이었다.** `docs/eye-cli-resident.md` 실측(Haiku, n=10): cold 방식 `result` 2.59 s, 종료 3.40 s, CLI 고유 몫은 시작 overhead 0.59 s + 종료 꼬리 0.83 s뿐. Eye 걸음 7.2 s 중 **약 3.7 s는 CLI 밖**(marks 수집, settle 대기 등)이고 아직 나눠 재지 않았다.
2. **대화를 그냥 쌓으면 반복한다.** 상주 프로세스에 메시지를 쌓았더니 2~10단계 답이 1단계와 똑같았다(10/10, 거의 같은 가짜 화면). 그래서 그때 결정은 "상주 대신 spare + `result`에서 반환"이었고, 둘 다 아직 구현 안 됐다.
3. **josh의 이득은 시작 비용이 아니라 기억이다.** josh도 무한정 쌓지 않는다. 그림을 쌓으면 1 MB당 2.1 s씩 늘어 82걸음째 25 s가 됐다는 주석이 있고(`PilotClaudeCode.swift:112-115`), 오래된 화면을 버리면 새 프로세스에 "지금까지 한 일"을 넘긴다.
4. **josh의 computer-use 형식은 CLI 경로에서 네이티브 도구가 아니다**(`PilotClaudeCode.swift:31-32`, `:198`). 0~1000 좌표보다 나은지는 아무도 안 쟀다. 재생 A/B(T3.1)로 정한다.

### 1.4 같은 기능, 다른 수준

| 기능 | Eye | 두 앱 |
|---|---|---|
| 여러 행동 streaming | 답당 4줄, 걸음마다 새 프로세스 | josh 12줄, 열린 프로세스 |
| 완료 확인 | 같은 모델 재질문 최대 2번(`EyeGoalState.maxChecks`), 8회 한도에서 차감 | josh `shows` 문장 판정 / Gemma 마지막 단계 무변화면 거부 |
| 반복 감지 | 직전과 같은 입력만 | josh 헛클릭 2번 → deadEnd, 4클릭 경로 반복 → goingRound |
| 입력 | Unicode 문자열 | josh 글자마다 실제 키(Sheets 같은 웹 앱) |
| 웹 요소 | AX 웹 트리를 켜는 코드 없음 | Gemma `AXEnhancedUserInterface` |

---

## 2. 목표 수치와 지킬 것

"같은 수준"은 숫자로 판정한다.

| 지표 | 지금 | 목표 | 참고 |
|---|---|---|---|
| 실사용 40과제 성공률 (Haiku) | 미측정 | **≥ 75%** | josh Haiku 37/48 = 77%(실계정, 개발자 측정) |
| 실사용 40과제 성공률 (Sonnet·Terra) | 미측정 | **≥ 80%** | |
| 같은 과제를 josh 앱으로 돌렸을 때와 차이 | — | **≤ 5%p** | T0.9가 최종 판단 기준 |
| 클라우드 한 걸음 p50 (Haiku) | 7.2 s | **≤ 3.5 s** | josh 첫 행동 약 1 s(개발자) |
| 요청 → 첫 행동 p50 | 미측정 | **≤ 3 s** | |
| 일상 명령 중 규칙으로 끝나는 비율 / p95 | 미측정 | **≥ 50% / ≤ 0.8 s** | Gemma everyday 10/11 규칙 |
| 반복·무진전으로 끝난 과제 | 미측정(벤치에선 자주) | **≤ 5%** | |
| 거짓 완료(다 했다는데 덜 됨) | 미측정 | **≤ 3%** | |
| 로컬 단일 판단 정확도 | Qwen 2B 4/20(그림, 생성) | **≥ 90%**(AX 글자, 객관식) | Gemma 공개 98%(영어, 개발자) |

**지킬 것**

- 유료 API 없음. josh의 Jev가 하는 일(`expect`·`done shows` 판정)은 AX·OCR·로컬 yes/no·같은 구독 모델로 대체한다.
- 행동 직전 대상 재확인, 위험 카드, 민감 앱 매번 확인. 새 행동(menu·키·hover)도 같은 위험 규칙을 통과한다. `menu` 경로에 Delete/삭제/Send/보내기/Quit 같은 말이 있으면 카드로 묻는다.
- Claude·ChatGPT 두 회사 구독, 한국어 음성·규칙.
- 화면 기록은 옵트인, 이 Mac 안, 0600, 7일 자동 삭제, 민감 앱 제외.
- 모든 변경은 재생 숫자로 판단한다. 실사용 실패는 재생 과제로 먼저 추가하고 고친다.

---

## 3. 모듈화가 계획에 주는 제약 (e11f21f 코드 사실)

| 사실 | 근거 | 계획에 주는 뜻 |
|---|---|---|
| Eye 전체가 `app/modules/AIEye`(27파일, 9,488줄). 옛 `app/macos/EyeApp.swift`(2,248줄)는 없고 `EyeController`(902)·`EyeRun`(1,499)·`EyePanel`(406)·`EyeOverlay`(348)·`EyeModelMenu`(282) 등으로 나뉨 | C4~C5b (6b53d81, 14dea86, fd197ac) | 옛 계획의 파일 경로는 전부 틀림. 이 문서의 경로가 기준 |
| `EyeRun.swift` 1,499줄, 그중 `loop()` 한 함수가 726~1304행(약 580줄). 1305행부터 `unsafeStale`·`verifyStep`, 1336행 근처에 `mouseWatch` 등 저장 프로퍼티. `private` 멤버 75개 | `EyeRun.swift:726` | 단계 2·3·5의 거의 모든 변경이 `loop()`에 닿는다. 먼저 나눈다(P) |
| **MacControl(957)·MacElements(642)가 AIEye 안**. App `ToolHub`·`RunConditionsApp`이 채팅 AI의 `mac_*` 도구로 같은 코드를 씀 | `app/macos/ToolHub.swift`의 `import AIEye` | menu·글자별 키·웹 AX를 여기 넣으면 Eye와 채팅이 같이 좋아짐. `testMacHands`·`testMacElements`가 같이 걸림 |
| Eye의 모델 호출은 `EyeController.sendCloud`(`EyeController.swift:600`) → `ModelHub.stream/ask` | | 클라우드 개선의 연결점은 이 함수 하나 |
| `ModelHub.stream`은 "No web and no session"(`ModelHubRun.swift:91`), `ModelRequest.ephemeral`(`:7`)은 기록 안 남기는 호출 | | 세션 기억(2-3 (d))을 쓰려면 ModelHub에 새 공개 API, ephemeral·keepsRecord 규칙과 충돌 확인 |
| 로컬은 `ScreenModelSession` 프로토콜(`AIRuntime/LocalScreenSession.swift:7`): keyframe/delta/decide/checkpoint | | 객관식은 이 프로토콜에 `score`·`yesNo` 추가, 값은 AIModels `Screen*` 옆, 계산은 `app/resources/mlx_eye` |
| 상수: `EyeRun.cloudLimit = 8`(`:32`), `EyePrompt.most = 4`(`:19`), `EyeGoalState.maxChecks = 2`(`:89`), `EyeRecovery.limit = 3`(`:18`) | | 1a-3, 1a-4, 3-7, 5-7이 바꿀 값 |
| 순수 판단 `EyeGoalState`(230줄)는 화면 없이 fake로 테스트됨 | | EyeMemory·EyeGuards·EyePlan을 그 옆 순수 파일로 |
| 줄 단위 streaming `EyeCloudCall`(72줄): 첫 줄 즉시 실행, `nextLine`이 화면을 보며 다음 줄 대기, 바뀌면 남은 줄 버림(`fits`) | f802cd6 | 5-1(반응 없으면 남은 줄 취소)은 이 구조 위에 |
| 이미 있는 측정 도구: `EyeTiming`(eye.jsonl, 숫자만), `EyeBench`, `tools/live_replay.py`(로컬 JSONL 재생), `tools/bench/eye_cli_resident.py`, `tools/tests/fake_claude.py` | | 단계 0은 넓히는 일. 재생 러너는 새로 만들되 앱 코드를 그대로 부르게 |
| 모듈 점유 상한 25%, AIEye ≈ 11% | `size_limits.txt` | 2만 줄이 돼도 약 21%. 여유는 크지 않다 |
| 문서 불일치: `docs/EYE.md`의 Observe/Execute, `EyeWorkflow.swift`·`EyeIntent.swift` 주석의 "AIIntegrations", `tools/test_map.txt` AIIntegrations 줄의 Eye 테스트 | | P4 |

---

## 4. 구조: 각 단계가 들어갈 자리

![모듈별 자리](images/eye-plan-modules.svg)

```
App (app/macos) ─ 설정 토글 · 앱 노트 화면 · 채팅 mac_* 노출 (UI 채팅 뒤)
AIEye
  EyeRun → EyeLoop / EyeStep / EyeSettle          ← P
  EyeGoalState + EyeMemory · EyeGuards · EyePlan  ← 2 · 5  (순수)
  EyePrompt · EyeAnswerMap · EyeHands · EyeExpect ← 3
  EyeScreen · EyeMarks                            ← 1a · 4
  MacControl · MacElements (채팅 mac_* 공용)       ← 3 · 4 · 5
  EyeIntent · EyeKeymap + eye_keymap.json         ← 6
  EyeTrace · EyeTiming                            ← 0
   │ ModelHub만
AIRuntime
  ScreenCloudCall(새): warm · send · cancel        ← 1b · 2
  Answerer / CLIClaude: result 즉시 반환 · spare   ← 1b
  CLICodexAppServer: 줄 단위 검토                  ← 1b-5
  LocalScreenSession: + score · yesNo              ← 6
AIModels: Screen* 값 + ScreenChoice/ScreenScore    ← 6
app/resources/mlx_eye: 후보 토큰 확률               ← 6
tools/: tests/eye_replay.swift · bench/eye_tasks/  ← 0
```

세 가지 원칙:

1. **판단은 순수 파일에.** `loop()`에는 "보기 → 묻기 → 순수 판단 호출 → 실행"만 남긴다. 반복 막기·무진전·coversAll·기억 형식은 화면 없이 mode2 테스트로 만든다. josh는 이게 `PilotClaude.swift` 2천 줄에 섞여 있다.
2. **클라우드 개선은 ModelHub 한 곳에.** 로컬에 `ScreenModelSession`이 있듯 클라우드에 `ScreenCloudCall`. Eye는 provider를 모르고 쓴다. Claude가 아니면 지금처럼 1회 호출로 감싼다.
3. **Mac 조작 개선은 MacControl에.** Eye 전용 동사를 따로 만들지 않는다. 새 동작은 기본 꺼짐으로 넣고 Eye에서 먼저 켠다.

---

## 5. 순서와 병렬 줄기

![순서](images/eye-plan-order.svg)

```
P 준비 ─ 0 측정 ─┬─ 1a 속도(Eye)     ─┐
                 ├─ 1b 속도(Runtime) ─┤
                 ├─ 2 기억           ─┼─ 5 실패 처리 ─ 7 품질 루프(계속)
                 ├─ 3 행동           ─┤
                 └─ 4 화면           ─┘
                 6 규칙·로컬 (병렬)
```

- P가 먼저다. 안 하면 상한 때문에 `EyeRun`에 아무것도 못 넣는다.
- 0이 그다음이다. 0이 없으면 나머지가 효과 있었는지 모른다. 단 줄기 C·D는 0과 무관하게 바로 해도 된다.
- 2와 3은 프롬프트·답 형식을 같이 바꾸므로 3이 2의 기록 형식을 쓴다.
- 5는 2(기록)·3(`done shows`)에 기댄다.
- 마일스톤: 단계 1·2·3·5가 끝날 때마다 40과제를 다시 돌린다.

**동시에 돌릴 수 있는 줄기** (파일이 안 겹침)

| 줄기 | TODO | 시작 조건 |
|---|---|---|
| A AIRuntime | T6.3 → T6.4는 바로. T1b.1 → T1b.2 → T1b.3은 기준선(T0.8) 뒤 |
| B AIEye 순수 | T2.1 → T2.7, T5.2 → T5.3 | P3 뒤 |
| C MacControl/MacElements | T4.2, T5.4, T3.11 | 바로 |
| D tools | T0.5 → T0.7, T0.10 | 바로 |

---

## 6. 단계별 상세

각 표: 할 일 / 파일 / 테스트·비고. TODO ID는 7절.

### 단계 P — 준비 (동작 변경 없음)

**왜:** `EyeRun.swift` 1,499줄. 상한을 올려도 600줄짜리 `loop()`에 계속 쌓이면 josh의 `PilotClaude.swift`처럼 된다.

| # | 할 일 | 파일 | 테스트 |
|---|---|---|---|
| P-1 | `loop()`의 **한 걸음 보기**(feed·marks·keyframe)를 떼어 냄. 같은 클래스의 extension을 같은 모듈 새 파일에(같은 모듈 타입이라 규칙 위반 아님). **저장 프로퍼티는 extension에 못 넣으므로** `EyeRun.swift` 클래스 본문에 남긴다. 다른 파일에서 쓰는 `private` 멤버는 `private` → internal(`public` 아님)로만 넓힌다. 같은 모듈 안이라 공개 API(docs/api)는 안 바뀜 | `EyeRun.swift` → `EyeLoop.swift` | testEye, testEyeCloudCLI, testEyeRecovery 전후 같음 |
| P-2 | **결정 처리**(EyeGoalState 호출·카드·guard)와 **실행·확인**(perform·verifyStep) | → `EyeStep.swift` | 위 |
| P-3 | 화면 대기·앞 앱 대기·사용자 입력 감시(1305~1499행의 함수들. `mouseWatch`·`lastUserInput`·`lastUserPress` 같은 저장 프로퍼티는 클래스 본문에 남김) | → `EyeSettle.swift`, `python3 tools/check_modules.py sizes --lower` | check_modules |
| P-4 | `docs/EYE.md` 현재 흐름으로, 주석의 "AIIntegrations" → AIEye, `test_map.txt`에서 Eye 테스트를 AIEye 줄로 | docs, 주석, test_map | check_modules G6 |

**완료 기준:** `EyeRun.swift` ≤ 700줄, 테스트 결과 같음, 상한 변경 없음, 새 파일 각각 ≤ 700줄.
**주의:** test script의 `swiftc` 파일 목록은 모듈 빌드(`build_modules.sh`)가 다루므로 AIEye 안 새 파일은 자동 포함되는지 확인.

### 단계 0 — 측정

| # | 할 일 | 파일 | 비고 |
|---|---|---|---|
| 0-1 | **EyeTrace**: 걸음마다 화면 PNG·marks·보낸 프롬프트·받은 답·실행한 행동·결과를 남김. `EyeTiming`의 "숫자만" 원칙은 그대로 두고 별도 파일 | 새 `AIEye/EyeTrace.swift`, 기록 지점은 P의 세 조각 | 옵트인(기본 꺼짐), 0600, 7일 자동 삭제, 민감 앱 기록 안 함. 설정 토글은 App(UI 채팅 뒤), 그 전엔 `defaults` 키 |
| 0-2 | **걸음 시간 8구간**: 캡처 / marks / settle / 호출 시작 / 첫 token / `result` / 프로세스 끝 / 실행 | `EyeTiming.swift`, `EyeCloudCall`(이미 `callTTFAMS`) | 첫 token·`result` 시각은 Runtime이 알려 줘야 함 → ModelHub에 **반환 동작은 그대로 둔 채** 시각만 넘기는 계측(예: 끝난 호출의 타이밍 값)을 먼저 넣는다. 그래서 기준선(T0.8)은 지금 동작으로 잰다. 최적화(T1b.1)는 그 뒤 |
| 0-3 | **eye-replay**: EyeTrace 걸음을 프롬프트·모델·좌표 방식만 바꿔 다시 보내고 첫 행동이 정답과 맞는지·시간을 채점 | 새 `tools/tests/eye_replay.swift`(mode2 `replay` 모드) | **앱의 `EyePrompt`·`EyeAnswerMap`을 그대로 부르는 Swift**여야 한다. Python으로 프롬프트를 다시 쓰면 앱과 어긋남. 정답은 성공 회차 행동 또는 수동 라벨. **두 모드를 분리:** (1) 자동 테스트 모드는 저장소에 넣은 합성 기록(가짜 화면) + fake_claude만, `--affected`·전체 test에서 돈다 (2) 실제 모드는 EyeTrace 기록 + 실제 구독 CLI(임시 홈, 계정은 명시 인자)이고 `.ai-illuminati.json`의 별도 명령으로만 실행, 자동 테스트에 넣지 않는다. 실제 기록은 저장소에 커밋하지 않는다 |
| 0-4 | **40과제** + 끝 상태 판정: 브라우저 15 · Finder 5 · 시스템 설정 5 · 메일/캘린더/메모 8(테스트 데이터) · 한국어 음성 7. 판정은 AX 값·파일·URL·설정값 스크립트, 안 되면 전후 그림을 다른 회사 모델이 채점 | `tools/bench/eye_tasks/` | 테스트 계정·임시 홈만. 아래 "기존 6과제"를 브라우저 쪽 출발점으로 |
| 0-5 | 40과제 실행기(임시 홈 하네스) | 위 | 실기 E2E 하네스 재사용 |
| 0-6 | 기준선: Haiku·Sonnet·Terra × 2회. 실패 원인 분류: 오독 / 잘못된 대상 / 반복 / 거짓 완료 / 느림 / 막힘 | 보고서 `docs/eye-baseline.md` | |
| 0-7 | **josh 대조**: 영어로 가능한 과제를 josh 앱(Claude Code 구독, Jev 없음/있음)으로 | 보고서 | 최종 판단 기준 |
| 0-8 | everyday 40문장(한/영): 규칙으로 끝나야 할 명령 | `tools/tests/eye_intent.swift`의 120문장 표 옆 | testEyeIntent |

**기존 브라우저 6과제**(2026-12-24, Playwright headless Chrome, 원래 Mac의 채팅 폴더 `eye-bench/`에만 있음, 저장소에는 없다):
도시·날짜·최저가(Google Flights) / 날짜 선택·검색 / Ginzton 검색(Google) / GitHub 저장소 Code 패널에서 HTTPS 주소 답하기 / Wikipedia Stanford의 Land 섹션 이동 후 60% 읽기 / 로컬 뉴스 페이지 팝업 닫고 폼 입력. 결과는 부록 10.2.

**완료 기준:** 기준선 표(성공률·걸음 시간 8구간·실패 원인 분포)와 josh 대조표. 같은 걸음을 두 프롬프트로 돌려 차이를 낼 수 있다.

### 단계 1a — 속도, Eye 쪽

| # | 할 일 | 파일 |
|---|---|---|
| 1a-1 | 0-2 결과로 CLI 밖 3.7 s를 나누고 큰 구간부터 줄인다 | `EyeSettle`, `EyeMarks`, `EyeScreen` |
| 1a-2 | marks 수집(0.4 s 예산)을 캡처·settle과 병렬로. 이전 걸음 AX 트리 캐시 + 바뀐 창만 다시 읽기(Gemma observer 캐시) | `EyeMarks.swift`, `MacElements.swift` |
| 1a-3 | 목표당 8회 한도(`cloudLimit`) → **무진전 3걸음 / 180 s / 행동 40**. 무진전은 2-1 기록(화면·AX 변화, 체크리스트 진행)으로 순수 판단 | `EyeGuards`(새), `EyeGoalState` |
| 1a-4 | 답당 4 → 12행동(`EyePrompt.most`). 결과를 봐야 하는 행동(`look`·`expect`·`done`) 뒤에서 끊기(`last` 집합, josh `lastInAReply`) | `EyePrompt.swift`, `EyeCloudCall` |

### 단계 1b — 속도, Runtime 쪽

| # | 할 일 | 파일 | 주의 |
|---|---|---|---|
| 1b-1 | (기준선 T0.8 뒤) `ephemeral` 1회 호출일 때 `result` 이벤트에서 바로 반환, 프로세스는 뒤에서 끝남(−0.8 s) | `Answerer.swift`, `CLIClaude.swift` | 채팅 경로는 그대로. `claude_cli.golden` 비교 |
| 1b-2 | **ScreenCloudCall** 공개 프로토콜: `warm()`, `send(prompt, images, onLines)`, `cancel()`. Claude는 spare+빠른 반환, 그 외는 지금 `ask/stream`으로 감쌈. `EyeController.sendCloud`를 이걸로 | 새 `AIRuntime/ScreenCloudCall.swift`, `EyeController.swift`, `docs/MODULES.md` 이유 | G8: Eye에 provider 상수가 생기면 안 됨 |
| 1b-3 | **spare**: 목표 시작 때와 호출 하나를 쓸 때마다 다음 `claude`를 미리 띄움(−0.5 s). 계정·모델·effort·run 조건이 다르거나 죽었으면 버리고 cold. Eye가 꺼지면 정리 | 위 | 계정별 설정 폴더 격리(ToolHome)·usage kind `eye` 집계가 맞는지가 가장 큰 확인 항목 |
| 1b-4 | Haiku thinking(약 200 tokens) 끄기 측정, 재생 A/B로 정확도 영향 | `CLIClaude` 인자, eye-replay | |
| 1b-5 | Codex: `CLICodexAppServer`로 줄 단위 streaming이 되는지 검토, 되면 같은 ScreenCloudCall 뒤에 | `CLICodexAppServer.swift` | 지금 Codex는 답이 끝나야 실행 |

**완료 기준(1a+1b):** 40과제 Haiku 걸음 p50 ≤ 3.5 s, 첫 행동 p50 ≤ 3 s, 성공률 하락 없음.

### 단계 2 — 기억

**왜:** 모델은 자기 클릭이 아무것도 안 바꿨다는 것, 바로 전 화면, 자기 계획을 모른다. 반복과 거짓 완료의 직접 원인이다.

| # | 할 일 | 파일 |
|---|---|---|
| 2-1 | **EyeMemory(순수)**: 최근 8걸음 `행동 → 결과` (결과: 화면 바뀜 / 변화 없음 / 실행 안 됨+이유 / 카드 거절). 오래된 건 한 줄로 접음. `EyeGoalState.told`의 "Done so far" 대체 | 새 `AIEye/EyeMemory.swift`, `EyeGoalState` |
| 2-2 | 직전 화면 1장을 작게 함께 보냄(그림 최대 2장) | `EyePrompt`, ScreenCloudCall `images` |
| 2-3 | **문맥 방식 A/B**(eye-replay): (a) 지금 (b) 2-1 (c) 2-1+2-2 (d) ScreenCloudCall 세션 유지 + 오래된 화면이면 새 세션(josh). (d)에서 "쌓으면 같은 답 반복"이 다시 나오는지 확인. 비슷하면 단순한 (b)/(c) | eye-replay |
| 2-4 | `remember` 노트(목표 안: "이 사이트는 날짜를 글자로 못 넣음") | `EyePrompt`, `EyeMemory` |
| 2-5 | 앱별 노트: 성공한 경로, 앱당 20줄, 민감 앱 제외. 저장은 AIEye | 새 `AIEye/EyeAppNotes.swift` |
| 2-6 | 앱별 노트 보기/지우기 화면 | App (UI 채팅 뒤) |
| 2-7 | **EyePlan(순수)** 체크리스트: 첫 답에서 요청을 항목으로, 걸음마다 진행 | 새 `AIEye/EyePlan.swift` |

(d)를 고르면 ScreenCloudCall에 `session` 옵션을 더한다. 먼저 `ephemeral`·`keepsRecord` 규칙과 부딪히는지 확인한다(Eye 호출이 채팅 기록·세션 저장에 남으면 안 됨).
**완료 기준:** A/B로 방식 결정. 40과제 반복·무진전 종료가 기준선의 절반 이하, 성공률 상승. 입력은 글자 위주, 그림 최대 2장.

### 단계 3 — 행동 어휘

| # | 할 일 | 파일 | 같이 좋아지는 곳 |
|---|---|---|---|
| 3-1 | 좌표 방식 A/B: 0~1000 / 스크린샷 픽셀 / 번호표 우선. 어느 쪽이든 실행 직전 그 점 아래 AX 재확인은 유지 | eye-replay | |
| 3-2 | 동사 정리: computer-use 이름(`left_click`, `double_click`, `triple_click`, `right_click`, `mouse_move`, `left_click_drag`, `key`, `type`, `scroll`, `wait`, `zoom`)으로 옮기고 ⌘/⇧ 클릭·hover·세 번 클릭 추가 | `EyePrompt`, `EyeAnswerMap`, `EyeHands`, `MacControl` | 채팅 `mac_click` |
| 3-3 | **menu ①**: 앞 앱 메뉴 막대를 AX로 읽어 짧은 목록으로 프롬프트에 | `MacElements`, `EyePrompt` | |
| 3-4 | **menu ②**: 닫힌 메뉴를 열지 않고 AXPress(Gemma `ClosedMenus`), 위험 메뉴 이름은 카드 | `MacControl` | 채팅 `mac_menu` 후보 |
| 3-5 | `open url` 탭 재사용(브라우저 탭 목록 AX) | `EyeHands`, `MacElements` | |
| 3-6 | `place_window` 왼쪽/오른쪽/최대화 | `MacControl` | 채팅 |
| 3-7 | `look region`: 일부를 원본 해상도로 잘라 다음 걸음에 | `EyeScreen`, `EyePrompt` | |
| 3-8 | **EyeExpect 판정기** `expect "…" within s`: ① AX 값·제목 문자열 ② OCR ③ 로컬 yes/no(6-6) ④ 같은 모델 다음 걸음 | 새 `AIEye/EyeExpect.swift` | |
| 3-9 | `done shows "…"`를 3-8로 판정, 지금의 `verifyCloud`(같은 모델 재질문 최대 2번) 대체. 마지막 행동이 아무것도 안 바꿨으면 완료 거부(Gemma) | `EyeGoalState.maxChecks`, `EyeExpect` | 호출 수 감소 |
| 3-10 | `hand_over shows "…"`: 로그인·2FA를 넘기고 조건이 보이면 자동 재개(지금 `ask`는 목표 종료) | `EyeGoalState`, `EyeTurn` | |
| 3-11 | 스위치: 켜기/끄기면 AX로 현재 상태를 먼저 읽고 필요할 때만 누름(Gemma `Switches`) | `MacElements` | 채팅 |
| 3-12 | 채팅 AI에 menu·place_window 노출 여부 | App `ToolHub` | 사용자 결정 |
| 3-13 | Codex 경로도 같은 동사(provider 몰라도 같은 프롬프트) | `EyePrompt` | |

새 동사마다: `EyeAnswerMap` 테스트(이미 "EyePrompt가 보여 주는 동사 전부"를 도는 구조), 위험 규칙 테스트, `testMacHands`.
**완료 기준:** 좌표 방식 결정, 40과제 평균 걸음 수 감소·성공률 상승, 메뉴로 끝나는 과제(내보내기·보기 전환)는 1~2걸음.

### 단계 4 — 화면

| # | 할 일 | 파일 |
|---|---|---|
| 4-1 | 창 crop: 작업 창이 화면의 1/4보다 작으면 그 창만 최대 1280 px(josh `focusArea`) | `EyeScreen`, `EyePrompt.shrunk` |
| 4-2 | Chrome `AXEnhancedUserInterface`, Electron `AXManualAccessibility` 켜기(지금 코드에 없음). 웹 10페이지에서 번호표 수·정답 포함률 전후 | `MacElements`(채팅 `mac_ui`도 웹을 더 잘 읽음) |
| 4-3 | 웹 번호표 우선순위(화면 안 → 큰 것, 링크·버튼·입력칸), 못 찾으면 "다음 묶음"(Gemma 3묶음 더) | `EyeMarks` |
| 4-4 | 깨끗한 캡처 테스트: Eye 패널·오버레이가 캡처에 안 들어감 | testEye |

**완료 기준:** 웹 정답 요소 포함률 상승, 작은 창 과제 오독 감소(재생).

### 단계 5 — 실패 처리 (대부분 순수 파일)

**왜:** josh `PilotClaude.swift` 2천 줄의 대부분이 이 층이다. 장치를 먼저 만들고 단계 7 루프로 늘린다.

| # | 할 일 | josh 대응 | 파일 | 테스트 |
|---|---|---|---|---|
| 5-1 | 클릭 반응 확인 ≤1.2 s, 없으면 남은 줄 취소하고 "Not executed"를 모델에 | 클릭마다 확인 | `EyeStep`, `EyeCloudCall.nextLine` | testEyeCloudCLI |
| 5-2 | **deadEnd**: 같은 곳(반경 안) 무변화 2번째 경고, 3번째 차단 | `deadEnd` | 새 `AIEye/EyeGuards.swift` | 순수 |
| 5-3 | **goingRound**: 클릭 8번 이상 뒤 최근 4클릭이 3곳 이상이고 앞에서 그대로 반복 → 차단. **lookFirst**: 확인 행동 없이 12개 넘으면 먼저 화면 보기 | `goingRound`, `lookFirst` | `EyeGuards` | 순수 |
| 5-4 | 글자별 실제 키 입력(Sheets·Docs·Notion, Unicode가 안 먹은 경우) + 입력 후 AX 값 확인 | 글자별 키 | `MacControl` | testMacHands |
| 5-5 | 말로 끼어들기: 목표를 버리지 않고 "사용자가 덧붙임: …"으로 합쳐 계속. "멈춰"·Esc×2는 그대로 중단 | 새 말이 이김 | `EyeController`, `EyeTurn`, `EyeVoice` | testEye |
| 5-6 | **coversAll**: `done` 때 EyePlan 남은 항목이 있으면 거부하고 알려 줌 | `coversAll` | `EyeGuards`, `EyePlan` | 순수 |
| 5-7 | 출력 복구: 깨진 줄·텍스트로 쓴 호출(`<invoke>`)·빈 답 되살리기 또는 한 번 재요청. 같은 사이트 오류 화면 2번이면 재시도 멈추고 설명(벤치에서 Sonnet이 Reload 반복) | `<invoke>` 복구 | `EyePrompt.LineFeed`/`parseAll`, `EyeRecovery` | 순수, testEyeRecovery |

**완료 기준:** 반복·무진전 종료 ≤ 5%, 거짓 완료 ≤ 3%. 장치마다 재생 과제 + 순수 테스트.

### 단계 6 — 규칙·로컬 (병렬)

| # | 할 일 | 파일 |
|---|---|---|
| 6-1 | 규칙 확장 ①: 앱별 단축키 표(한/영 명령어), 메뉴 명령 직접 실행("새 탭", 앱에 없으면 "TextEdit에는 새로고침이 없어"로 거절). `EyeIntent`는 순수 파서로 두고 표는 새 파일·리소스 | 새 `AIEye/EyeKeymap.swift`, `app/resources/eye_keymap.json` |
| 6-2 | 규칙 확장 ②: 스위치("와이파이 꺼"), 정정("사파리, 아니 메모"), 계산·시간 즉답 | `EyeIntent`, `EyeKeymap` |
| 6-3 | `ScreenModelSession`에 `score(candidates)`·`yesNo(question)`, 값 타입은 AIModels | `AIRuntime/LocalScreenSession.swift`, AIModels `Screen*` 옆 |
| 6-4 | `mlx_eye`에 후보 토큰 확률 계산(생성 안 함). `grammar.py`의 logits 처리 재사용 | `app/resources/mlx_eye/engine.py`, `server.py` |
| 6-5 | 로컬 객관식 판단: AX 요소 글자(최대 51, ID A~z), 기준 미만이면 묻기, 후보 순서를 섞어 다시 계산해도 같아야 통과. router 8종(click·press·type·scroll·open·answer·decline·ask) | `AIEye/EyeBrain.swift`(LocalEyeBrain) |
| 6-6 | 개조 Gemma vs 기본 Gemma 4 E2B vs Qwen3.5 2B 객관식 비교: **앱 밖 스크립트**(LiteRT-LM nightly, macOS 27). 정확도·지연·메모리 | `tools/bench/` |
| 6-7 | 로컬 yes/no → EyeExpect ③ | `EyeExpect` |

LiteRT를 앱에 넣는 건 새 바이너리·라이선스·엔진 관리가 생기는 결정이라 6-6 결과를 보고 따로 묻는다. 한국어 LoRA도 그 뒤(학습 코드가 공개돼 있지 않아 직접 만들어야 함).
**완료 기준:** everyday ≥ 50% 규칙으로 끝, p95 ≤ 0.8 s. 로컬 객관식 단일 판단 ≥ 90%.

### 단계 7 — 품질 루프 (계속)

- 프롬프트·행동을 바꿀 때마다 eye-replay 회귀: 합성 기록 모드는 자동 테스트로, 실제 기록 모드는 명시적 명령으로. 기준선보다 떨어지면 합치지 않는다.
- 주 1회 40과제, 결과를 `docs/eye-baseline.md`에 한 줄씩.
- 실사용 실패는 **재생 과제로 추가한 뒤** 고치고, 순수 파일 주석에 날짜와 사례를 남긴다(josh 방식).
- replay를 커밋 hook에 넣는 건 guard 변경(`.githooks`)이라 승인 필요. 그 전에는 `test_map.txt`에만 추가해 AIEye 변경 때 `--affected`가 **합성 기록 모드**를 고르게 한다(실제 계정 모드는 절대 자동으로 돌지 않음).

josh와 Gemma의 "검증된 수준"은 기능을 한 번 들여와서 생긴 게 아니라 이 루프를 몇 달 돌린 결과다. 그래서 이 단계는 끝나지 않는다.

---

## 7. TODO 전체 표 (약 30분 단위)

`→` 선행. 모듈: E=AIEye, R=AIRuntime, M=AIModels, A=App, T=tools, D=docs.
TODO 보드에 올릴 때는 이 줄의 "할 일"을 제목으로, "완료 기준"을 Done when으로, 6절 해당 줄을 detail로 쓴다.

| ID | 할 일 | 모듈 | 선행 | 완료 기준 |
|---|---|---|---|---|
| P1 | EyeRun.loop 분할 ① 보기 조각 → EyeLoop.swift | E | — | 테스트 전후 같음, EyeRun 줄 수 감소 |
| P2 | 결정 처리·실행 확인 → EyeStep.swift | E | P1 | 위 |
| P3 | 대기·입력 감시 → EyeSettle.swift, sizes --lower | E | P2 | EyeRun ≤ 700줄, 상한 변경 없음 |
| P4 | EYE.md·주석·test_map 정리 | D | — | EYE.md가 현재 코드 흐름, check_modules 통과 |
| T0.1 | EyeTrace 기록(옵트인·0600·7일·민감 앱 제외, defaults 키) | E | P3 | 켜면 걸음 기록, 끄면 없음, 7일 삭제 테스트 |
| T0.2 | EyeTiming 8구간 + ModelHub 시각 계측(반환 동작 그대로) | E·R | P3 | eye.jsonl에 8개 숫자 필드, golden 같음 |
| T0.3 | eye-replay ①: mode2 replay 모드(합성 기록+fake_claude), 기록 재전송·첫 행동 채점 | T | T0.1 | 합성 기록으로 점수·시간 출력, 자동 테스트에 실제 계정 없음 |
| T0.4 | eye-replay ②: 실제 기록 모드(별도 명령, 임시 홈), 프롬프트/모델/좌표 변형, 결과 표 | T | T0.3 | 두 변형 비교표, 명령이 `.ai-illuminati.json`에 따로 |
| T0.5 | 40과제 정의 + 판정(브라우저·Finder·설정) | T | — | 25과제 정의와 판정 스크립트 |
| T0.6 | 40과제 판정(메일·캘린더·메모 테스트 데이터, 한국어 음성) | T | T0.5 | 나머지 15과제 |
| T0.7 | 40과제 실행기(임시 홈, 별도 명령) | T | T0.5, T0.6 | 한 명령으로 전부 실행·결과 JSON |
| T0.8 | 기준선 + 실패 분류 보고서(지금 동작으로) | D | T0.2, T0.6, T0.7 | `docs/eye-baseline.md` |
| T0.9 | josh 대조 측정 | D | T0.5 | 대조표 |
| T0.10 | everyday 40문장 | T | — | testEyeIntent에 표 추가 |
| T1a.1 | 3.7 s 분해 결과로 가장 큰 구간 줄이기 | E | T0.8 | 해당 구간 p50 감소 수치 |
| T1a.2 | marks 병렬·AX 캐시 | E | T1a.1 | marks 구간 감소, testEye |
| T1a.3 | 8회 한도 → 무진전 3걸음/180 s/행동 40 | E | T2.1 | 순수 테스트, 한도로 끊기는 과제 0 |
| T1a.4 | 답당 12행동 + 확인 행동 뒤 끊기 | E | P3 | testEyeCloudCLI |
| T1b.1 | result 즉시 반환(ephemeral 1회 호출만) | R | T0.8 | golden 같음, 종료 대기 제거 측정 |
| T1b.2 | ScreenCloudCall 프로토콜 + 1회용 구현, sendCloud 연결 | R·E | T1b.1 | G8 통과, MODULES.md 이유, `check_modules.sh snapshot`, testEye |
| T1b.3 | spare(warm), ToolHome 격리·usage 확인 | R | T1b.2 | 시작 overhead 감소, 격리 테스트 |
| T1b.4 | thinking 끄기 A/B | R | T0.4 | 정확도·시간 표 |
| T1b.5 | Codex app-server 줄 단위 검토 | R | T1b.2 | 가능/불가 결론과 근거 |
| T2.1 | EyeMemory 순수 + told 교체 | E | P3 | 순수 테스트, 프롬프트에 8걸음 기록 |
| T2.2 | 직전 화면 1장 | E | T2.1, T1b.2 | 그림 2장 전송 |
| T2.3 | 문맥 A/B 4종, 결정 | T | T0.4, T2.2 | 결정과 숫자 |
| T2.4 | remember 노트 | E | T2.1 | 다음 걸음 문맥에 들어감 |
| T2.5 | 앱별 노트 저장 | E | T2.4 | 앱당 20줄, 민감 앱 제외 테스트 |
| T2.6 | 앱별 노트 보기/지우기 화면 | A | T2.5, UI 채팅 끝 | 화면에서 보기·지우기 |
| T2.7 | EyePlan 체크리스트 | E | T2.1 | 순수 테스트 |
| T3.1 | 좌표 A/B, 결정 | T | T0.4 | 결정과 숫자 |
| T3.2 | 동사 정리 + 수정키 클릭·hover·세 번 클릭 | E | T3.1 | EyeAnswerMap·testMacHands |
| T3.3 | menu ① 메뉴 막대 읽기 | E | T3.2 | testMacElements |
| T3.4 | menu ② AXPress·위험 메뉴 카드 | E | T3.3 | 위험 규칙 테스트 |
| T3.5 | open 탭 재사용 | E | T3.2 | 같은 사이트 탭으로 이동 |
| T3.6 | place_window | E | T3.2 | testMacHands |
| T3.7 | look region | E | T3.2 | 원본 해상도 crop 전송 |
| T3.8 | EyeExpect 판정기(AX·OCR) | E | T3.2 | 순수/fake 테스트 |
| T3.9 | done shows로 verifyCloud 대체 + 무변화면 완료 거부 | E | T3.8 | 재질문 호출 0 |
| T3.10 | hand_over shows | E | T3.8 | 조건 보이면 재개 |
| T3.11 | 스위치 상태 읽기 | E | — | testMacElements |
| T3.12 | 채팅 mac_*에 menu·place_window 노출 | A | T3.4, T3.6, 사용자 결정 | ToolHub 도구, 같은 안전 규칙 |
| T3.13 | Codex 경로 동사 맞추기 | E | T3.2 | 같은 프롬프트로 Codex 답 파싱 |
| T4.1 | 창 crop | E | P3 | 좌표 변환 테스트 |
| T4.2 | Chrome/Electron 웹 AX 켜기 + 10페이지 측정 | E | — | 번호표 수·포함률 전후 |
| T4.3 | 웹 번호표 우선순위·다음 묶음 | E | T4.2 | 재생에서 포함률 |
| T4.4 | 깨끗한 캡처 테스트 | T | — | testEye |
| T5.1 | 클릭 반응 확인·남은 줄 취소 | E | T2.1 | testEyeCloudCLI |
| T5.2 | EyeGuards: deadEnd | E | T5.1 | 순수 테스트 |
| T5.3 | EyeGuards: goingRound·lookFirst | E | T5.2 | 순수 테스트 |
| T5.4 | 글자별 키 입력·확인 | E | — | testMacHands |
| T5.5 | 말로 끼어들기 | E | P3 | testEye |
| T5.6 | coversAll | E | T2.7, T3.9 | 순수 테스트 |
| T5.7 | 출력 복구·사이트 오류 반복 멈춤 | E | — | 순수, testEyeRecovery |
| T6.1 | EyeKeymap + 메뉴 명령·거절 | E | T0.10 | testEyeIntent |
| T6.2 | 스위치·정정·즉답 규칙 | E | T6.1 | testEyeIntent |
| T6.3 | ScreenModelSession.score/yesNo + AIModels 값 | R·M | — | 계약 테스트, MODULES.md 이유, `check_modules.sh snapshot` |
| T6.4 | mlx_eye 후보 점수 | T(resources) | T6.3 | Python 테스트 |
| T6.5 | 로컬 객관식 판단 + router | E | T6.4 | 20문제 재채점 |
| T6.6 | 개조 Gemma vs Qwen 2B 객관식(앱 밖) | T | T6.4 | 비교표 |
| T6.7 | 로컬 yes/no → EyeExpect | E | T6.3, T3.8 | fake 테스트 |
| T7.1 | replay를 test_map에(hook은 승인 후) | T | T0.4 | `--affected`가 replay 선택 |

62개. 마일스톤 판정: 단계 1·2·3·5 끝마다 40과제.

---

## 8. 사용자가 정할 것

| 언제 | 결정 | 추천 |
|---|---|---|
| 지금 | TODO 보드에 올릴지 | P1~P4와 줄기 C·D부터 |
| P 단계 | 파일 상한을 올릴지, 나눌지 | 나누기(상한 유지) |
| T1b.2 | ModelHub에 새 공개 API(ScreenCloudCall) | 추가, MODULES.md에 이유 |
| T2.3 결과 | 세션 유지(d)를 쓸지 | A/B에서 확실히 이길 때만 |
| T3.12 | 채팅 AI에도 menu·place_window | 준다(같은 안전 규칙) |
| T6.6 결과 | LiteRT 엔진을 앱에 넣을지 | 측정 뒤 결정 |
| T7.1 | replay를 커밋 hook에(guard 변경) | 기준선 안정 뒤 |

---

## 9. 위험과 확인할 것

- **EyeRun 분할 회귀:** 옮기기만 한다. testEye·testEyeCloudCLI·testEyeRecovery·실기 E2E로 전후 비교.
- **MacControl 공용 변경:** 채팅 `mac_*`가 같이 바뀐다. 새 동작은 기본 꺼짐, Eye에서 먼저 켠다.
- **spare와 계정 격리:** 계정별 설정 폴더(ToolHome), 사용량 집계(usage kind `eye`), Enterprise 잠금이 spare에서도 맞는지.
- **Eye 호출이 기록에 남는 문제:** 세션 방식(d)은 `keepsRecord`·ephemeral 규칙과 부딪힐 수 있다.
- **Claude CLI 변화:** stream-json·플래그 동작은 업데이트로 바뀔 수 있다. 1b-1은 golden 테스트로 고정.
- **구독 쿼터:** 문맥이 길어지면 토큰이 는다. 반대로 12행동/답과 `done shows`로 호출 수는 준다. 기준선과 비교.
- **개인 정보:** EyeTrace·앱 노트는 이 Mac 안, 민감 앱 제외, 기본 꺼짐. 40과제는 테스트 계정·데이터만.
- **UI 채팅 충돌:** `EyePanel`·`EyeOverlay`·`EyeModelMenu`·App 설정은 그 채팅이 끝난 뒤(T0.1 토글, T2.6).
- **목표 숫자:** josh 77%·Gemma 98%는 개발자 측정이고 과제·채점이 다르다. T0.9 직접 대조가 최종 기준.
- **모르는 것:** CLI 밖 3.7 s의 구성, Chrome에서 Eye 번호표의 웹 요소 포착률, 0~1000 좌표 vs 픽셀의 차이.

---

## 10. 부록

### 10.1 이미 잰 숫자

| 항목 | 값 | 출처 |
|---|---|---|
| Eye 클라우드 걸음 p50 (Haiku, 실사용) | 7.2 s | 실사용 테스트 기록 회차 3 |
| Claude CLI cold: 첫 token / result / 종료 (p50) | 2.23 / 2.59 / 3.40 s | `docs/eye-cli-resident.md` |
| CLI overhead / 종료 꼬리 | 0.59 / 0.83 s | 위 |
| 상주(resident) result | 1.03 s, 하지만 답 반복 10/10 | 위 |
| 정지 화면 20문제, Sonnet 한 걸음 | 2.9 s | 모델 비교 벤치 |
| 로컬 Qwen 2B 정지 화면 | 4/20 | 위 |

### 10.2 브라우저 다단계 6과제 (2026-12-24, `43c7612`, 클라우드 각 3회)

| 모델 | 목표 달성 | 달성 후 응답 | 전체 중앙값 / p90 (s) | 호출 합계 |
|---|---:|---:|---:|---:|
| Sonnet 5.5 | 15/18 | 13/18 | 15.5 / 49.2 | 74 |
| GPT-6.1-Terra | 15/18 | 15/18 | 19.3 / 46.1 | 71 |
| Haiku 5.5 | 10/18 | 9/18 | 18.4 / 53.0 | 81 |
| GPT-6-Luna | 10/17 | 10/17 | 15.0 / 39.3 | 47 |
| Qwen3.5 9B | 0/9 | 0/9 | 178.3 / 370.0 | 79 |

- 최저가 과제는 다섯 모델 모두 실패. Sonnet 2회차는 가격이 보이는 상태에서 8회 호출 한도에 걸렸다(→ T1a.3).
- 날짜 검색 뒤 사이트 오류에서 Sonnet은 Reload를 반복 제안하다 중단, Terra는 3회 모두 오류를 설명(→ T5.7).
- 중복 제안·행동: Haiku 6, Sonnet 4, 로컬 9B 14(→ T2.1, T5.2).
- 조건: headless Chrome 1512×900, 클라우드 마크 60·low effort·8회 호출·답당 4행동. 앱의 AX·승인 카드·완료 재확인은 포함 안 됨.

### 10.3 비교 대상 코드 위치

josh (`joshdeanski/skyfall` `67a158f`):

| 무엇 | 위치 |
|---|---|
| 작업당 프로세스, `--input-format stream-json` | `PilotClaudeCode.swift:499` |
| 예비 프로세스 prewarm | `PilotClaudeCode.swift:740` |
| 그림을 쌓으면 느려진 기록, 새 세션으로 넘기기(`session(for:)`) | `PilotClaudeCode.swift:112-115` |
| 도구를 시스템 프롬프트로 설명, `CALL name {json}` 줄 | `PilotClaudeCode.swift:31-32`, `:198` |
| `click_on`·`expect`·`look`·`hand_over`가 Jev 키에 묶임 | `PilotClaude.swift:438` |
| deadEnd · goingRound · lookFirst · coversAll · `<invoke>` 복구 · 끼어들기 | `PilotClaude.swift` (이름으로 grep) |
| 재생 시험 | `-pilotReplay` 인자 (grep) |
| 창 crop | `focusArea` (grep) |

Gemma (`PycKamil/skyfall` `56bf19c`): `Grammar`(421줄), `AppWords`(587), `AppIndex`(459), `keymap.json`, `ClosedMenus`, `Switches`, observer 캐시, `AXEnhancedUserInterface` 켜기, everyday·52과제 하네스. 이름으로 grep한다.

### 10.4 이전 문서

원래 Mac의 채팅 폴더에 있던 `Eye-vs-Skyfall-격차-분석.md`(12-24), `Eye-Skyfall-따라잡기-계획.md`(v1, `43c7612`), `Eye-Skyfall-따라잡기-계획-v2.md`(`e11f21f`)를 이 문서 하나로 합쳤다. 필요한 내용은 모두 여기 있다.
