# Eye 업데이트 계획 v2: josh · Kamil Skyfall의 장점을 한 앱에

상태: **계획만.** 코드는 아직 안 바꿨다. 작성 2026-12-25(PT), 기준 코드 `846be79`(main, AIEye는 `e11f21f`와 같음).
비교 대상: [joshdeanski/skyfall](https://github.com/joshdeanski/skyfall) `67a158f`(이하 josh, v1 때와 같음),
[PycKamil/skyfall](https://github.com/PycKamil/skyfall) `04da3e6` = 0.4.0(이하 Kamil; v1은 `56bf19c`, 그 뒤 77커밋).
두 저장소는 코드만 다시 읽었고 빌드·실행은 안 했다. 둘 다 MIT다.
v1(`846be79`의 이 파일)을 대신한다. v1에서 바뀐 것은 1.6절, v1 TODO와의 대응은 7절 "v1" 칸.
이 문서 하나만 읽고 다른 Mac에서 이어서 일할 수 있게 썼다.

---

## 한 장 요약

![최종 목표](images/eye-plan-merge.svg)

**한 줄:** josh에게서는 "클라우드 두뇌"(기억·여러 행동·실패 막는 장치)를, Kamil에게서는 "빠른 길과 손"(규칙·이 Mac 모델·AX로 확실하게 누르기)을 가져오고, 우리 안전·두 구독·한국어는 그대로 둔다.

1. **쉬운 명령은 빠른 길에서 끝낸다.** "새 탭", "와이파이 꺼" 같은 말은 규칙·앱 사전·이 Mac 모델 객관식으로 1초 안에, 구독 쿼터 없이 처리한다(Kamil).
2. **어려운 일만 클라우드로.** 그때는 josh처럼 한 일과 결과를 기록해 넘기고, 한 번에 행동 12개까지 받고, "이게 보이면 끝" 같은 확인 문장으로 끝을 판정한다. josh는 확인 기능을 유료 키(Jev)로 하지만 우리는 AX·OCR·이 Mac 모델로 대신한다.
3. **손은 하나로 모은다.** 누르기 전 대상 재확인(우리), AX로 직접 누르기·입력 확인(Kamil), 클릭 뒤 반응 확인(josh)을 `MacControl` 한 곳에 넣는다. Eye와 채팅 AI의 `mac_*` 도구가 같이 좋아진다.
4. **모든 변경은 숫자로 판정한다.** 걸음 기록 → 재생 채점 → 연습 페이지 → 40과제 → josh·Kamil 앱 대조.
5. **따라 하지 않는 것도 정했다.** "AX로 눌렀는데 안 바뀌면 마우스로 또 누르기"는 Kamil이 넣었다가 하루 만에 뺐다(같은 버튼 두 번 누름). 그림을 끝없이 쌓는 세션은 josh가 82걸음째 25초까지 느려진 걸 겪었다.

![요청이 지나가는 길](images/eye-plan-flow.svg)

![순서](images/eye-plan-order.svg)

---

## 목차

0. 다른 기기에서 시작하기
1. 세 앱 비교: 무엇을 가져오고 무엇을 안 가져오나
2. 최종 목표: 장점 점수표와 목표 숫자
3. 목표 구조
4. 모듈 제약과 자리
5. 순서 · 병렬 줄기 · 마일스톤
6. 줄기별 상세 (P, M, H, V, F, B, G, S, Q)
7. TODO 전체 표
8. 사용자가 정할 것
9. 위험과 확인할 것
10. 부록: 숫자 · 비교 대상 코드 위치

---

## 0. 다른 기기에서 시작하기

### 0.1 준비

```sh
git pull                                   # 이 문서가 있는 main
zsh tools/setup_dev.sh                     # pre-commit hook(모듈 검사) 설치, 한 번만
mkdir -p /tmp/skyfall && cd /tmp/skyfall   # 비교 대상은 저장소 밖에 둔다
git clone https://github.com/joshdeanski/skyfall.git josh && git -C josh checkout 67a158f
git clone https://github.com/PycKamil/skyfall.git kamil && git -C kamil checkout 04da3e6
```

- 비교 대상 코드는 **이 프로젝트에 복사하지 않는다.** 둘 다 MIT라 법적으로는 고지만 하면 되지만, 직접 만드는 쪽이 사용자 원칙이다. 방식·상수·단어 목록만 가져오고 출처를 주석에 남긴다(8절 결정 9).
- Kamil 앱과 개조 Gemma 비교(F9)는 **macOS 27**이 필요하다. 이 Mac은 Darwin 27.2라 된다.
- Claude·ChatGPT 구독 계정이 필요하다. 유료 API는 쓰지 않는다(프로젝트 조건).

### 0.2 읽는 순서

1. 위 "한 장 요약", 그다음 1~5절.
2. `AGENTS.md` "Module rules", `docs/MODULES.md` "Rules"·"Guards".
3. `docs/eye-cli-resident.md`: CLI 상주를 이미 재 본 결과. B1~B3과 B8의 전제다.
4. `docs/MAC_CONTROL_PLAN.md`: 채팅 AI용 `mac_ui`·`mac_run`·`mac_wait` 1단계(이미 있음). 줄기 H·V가 그 위에 쌓인다.
5. `docs/EYE.md`: **낡았다**(옛 Observe/Execute 설명). P4에서 고친다. 지금은 코드가 기준이다.
6. 일할 줄기의 6절 표와 7절 TODO 줄.

### 0.3 일하는 규칙 (이 계획에 특히 걸리는 것)

| 규칙 | 근거 | 이 계획에서 |
|---|---|---|
| 파일 1,500줄 상한, 넘으면 검사 실패. 상한을 올리는 건 guard 변경이라 사용자 승인 | `tools/size_limits.txt` | P 전엔 `EyeRun.swift`가 1,499줄이었다. 지금은 `EyeLoop`·`EyeAct`·`EyeSettle`로 나눠 각 700줄 아래(6절 P 결과) |
| AIEye는 모델에 **ModelHub로만** 닿는다. `Answerer`·`EyeEngine`·provider 상수(`.claude` 등)를 쓰면 실패 | `tools/model_access.txt`, 테스트 G8 | spare·빠른 반환은 AIRuntime에. Eye는 "Claude냐"를 묻지 않고 `info.kind`/abilities로 판단 |
| 새 `public` 이름마다 `docs/MODULES.md`에 이유, 그다음 `zsh tools/check_modules.sh snapshot`으로 `docs/api/<Module>.txt` 갱신 | AGENTS.md | ScreenCloudCall, score/yesNo, MacControl 새 함수 |
| 다른 모듈 타입의 `extension`에 로직 금지, 새 모듈·그래프 변경은 승인 | AGENTS.md | 새 모듈 안 만든다. AIEye·AIRuntime·AIModels 안에서 끝낸다 |
| 테스트·미리보기는 실제 앱 데이터와 격리(`mktemp -d`, `AI_ILLUMINATI_TEST_HOME`) | AGENTS.md | EyeTrace·연습 페이지·40과제 실행기·replay 전부 임시 홈 |
| 자동 테스트(`--affected`·전체)에는 **합성 기록과 fake CLI만.** 실제 화면 기록·구독 CLI를 쓰는 replay·40과제·대조는 별도 이름의 명시적 명령으로만 | AGENTS.md | 걸리는 테스트: testEye, testEyeCloudCLI, testEyeRecovery, testEyeIntent, testMacHands, testMacElements, testClaudeCLI(golden) |
| TODO는 약 30분 단위. 시간·시도 횟수로 멈추는 조건은 넣지 않는다. 시작한 TODO는 commit·push까지 | 사용자 규칙(todo-authoring) | 7절 표가 그 단위다 |
| `MacControl`·`MacElements`는 채팅 `mac_*`와 공용 | `app/macos/ToolHub.swift`의 `import AIEye` | 새 동작은 **기본 꺼짐**으로 넣고 Eye에서 먼저 켠다 |
| UI를 고치는 다른 채팅과 충돌 | — | `EyePanel`·`EyeOverlay`·`EyeModelMenu`·App 설정을 건드리는 TODO(M1 토글, B11, S2)는 그 작업이 끝난 뒤 |

### 0.4 첫 작업 추천

**P1 → P2 → P3**(EyeRun 분할)를 먼저 하고, 동시에 파일이 안 겹치는 네 묶음을 시작한다.

- 손: H1, H2, H4, H5, H7 (MacControl/MacElements)
- 눈: V1, V2, V6 (MacElements)
- 빠른 길: F2, F6 (EyeApps, AIRuntime·AIModels)
- 측정: M5, M6, M9 (tools)

---

## 1. 세 앱 비교: 무엇을 가져오고 무엇을 안 가져오나

### 1.1 규모 (Swift 줄 수, 테스트 제외 / 테스트)

| | 우리 Eye(AIEye) | josh | Kamil |
|---|---:|---:|---:|
| 앱 코드 | 9,488 | 28,350 | 51,120 |
| 테스트 | mode2 Eye 검사들(약 390) | 9,585줄, 27파일 | 19,362줄, 테스트 함수 1,062개 |
| 두뇌 | Claude·ChatGPT 구독 CLI + MLX 로컬 | Claude(API 키 또는 Claude Code 구독) | Gemma 4 E2B 개조, 이 Mac에서만(LiteRT, macOS 27) |
| 가장 큰 파일 | `EyeRun.swift` 1,499 | `PilotController.swift` 3,817 | `RealSession.swift` 4,879 |

줄 수는 목표가 아니다. 두 앱의 줄 수는 실제로 겪은 실패를 하나씩 막아 온 결과다. 따라 할 것은 **구조**다: 판단은 순수 코드로 떼어 테스트하고, 실패는 재생 과제로 남기고, 모델 호출은 한 창구로 모은다.

### 1.2 josh에서 가져올 것 (효과 큰 순)

josh는 "클라우드 모델이 오래 일하게 하는 법"이 강하다. 구독(Claude Code) 경로만 기준으로 본다.

| # | 무엇 | josh 코드 · 상수 | 우리 TODO |
|---|---|---|---|
| J1 | **답 하나에 행동 여러 개를 흘려 받으며 바로 실행.** 답당 최대 12개, 결과를 봐야 하는 행동(look·screenshot·zoom·expect·done·hand_over) 뒤에서 끊고 더 쓰면 interrupt | `PilotClaudeCode.swift:274-386`(`lastInAReply` :277, `mostCalls = 12` :279, interrupt :628-684) | B14 |
| J2 | **작업 기록.** 행동마다 결과 글을 남기고, 행동 뒤 새 화면을 마지막 결과에 붙이며 안 바뀌었으면 "The screen hasn't changed since." | `PilotClaude.swift:579-603`, `:1393-1404` | B6 |
| J3 | **그림은 1~3장만, 버릴 땐 한꺼번에**(캐시 보존). 5만 자 넘으면 오래된 걸음을 반으로 줄임 | `PilotClaude.swift:443-460`(`mostScreens = 3`, `screensKept = 1`), `:476-491` | B7 |
| J4 | **예비 프로세스(spare)와 세션 교체.** 작업당 프로세스 하나를 쓰되 그림이 쌓이면 새 프로세스에 글 기록을 넘김. 예비 프로세스는 패널을 열 때·말을 시작할 때 미리 띄움 | `PilotClaudeCode.swift:112-139`, `:742-773`, `PilotController.swift:641`, `:1520` | B1~B3, B8 |
| J5 | **클릭 뒤 0.6초 안 반응 확인.** 아무것도 안 바뀌면 남은 행동을 취소. 같은 곳(12 px 안)을 이미 두 번 눌렀으면 예외 | `PilotClaude.swift:1158-1173` | H12 |
| J6 | **실패 막는 장치들**: deadEnd(변화 없는 클릭 2번 뒤 3번째 거부), 같은 곳 네 번째 클릭(20 pt) 거부, goingRound(4클릭·3곳 이상이 앞과 같은 순서), lookFirst(확인 없이 키·입력·드래그 12개), 헛답 4번 연속 종료, 빈 답 2번까지 재요청 | `PilotClaude.swift:519-556`, `:1133-1155`, `:1362-1385` | G1~G3 |
| J7 | **remember 메모**: 12개 × 800자, 같은 내용은 교체, 5걸음마다 다시 보여 줌, 같은 앱이면 다음 작업에도 30분. 되돌릴 수 없는 단계 전에 페이지를 읽고 메모하라는 규칙 | `PilotClaude.swift:64-92`, `:302-306`, `:388-392` | B9 |
| J8 | **앱 노트**: "앱: 된 방법" 앱당 20개. 두 번 실패하면 작은 모델이 걸음 기록을 읽고 노트 정리 | `PilotAppNotes.swift:14-43`, `PilotClaude.swift:663-692` | B10 |
| J9 | **큰 도구**: `menu{path}`(앱 메뉴 목록을 처음 한 번 줌, 단축키·✓ 포함), `open`(열린 탭 재사용, 지어낸 주소는 사이트 첫 페이지), `place_window` | `PilotMac.swift:40-80`, `PilotController.swift:3106-3180` | H5, H6, H8, H9 |
| J10 | **작업 창만 잘라 보기**: 창으로 자르면 1.25배 이상 커질 때만, 바뀌면 모델에 알림 | `PilotController.swift:2599-2613` | V5 |
| J11 | **기다림이 똑똑함**: 클릭 뒤 변화 300 ms·키 뒤 180 ms 기다리고 90~150 ms 조용하면 진행. 10초 넘게 기다릴 땐 OCR로 새 글자 3개 이상 나타나면 깨움 | `PilotController.swift:2040-2120`, `PilotJev.swift:651-702` | H11, B17 |
| J12 | **글로 쓴 단계도 실행**: `<invoke>`나 글로 적은 호출을 파싱해 실행하고 대화엔 안 남김. 모르는 도구 이름은 버림 | `PilotClaude.swift:622-656`, `PilotClaudeCode.swift:377-379` | G4 |
| J13 | **말로 끼어들기**: 행동 직전마다 새 말이 있는지 보고 있으면 "Not executed: the user just said something new" | `PilotClaude.swift:880-886`, `:1252-1255` | G7 |
| J14 | **마우스 소유**: 첫 행동 전엔 사용자가 마우스를 움직여도 멈추지 않고, 첫 행동 때 가져감. 6 pt 이동이 끼어들기 | `PilotController.swift:1369-1428`, `PilotMonitors.swift:11-53` | H13 |
| J15 | **시험 체계**: 연습 페이지(채팅·메일·설정·시작), 과제 95개 + 실제 과제 48개, 음성은 `say`를 입력에 직접 | `PilotTest/pages`, `Test/PilotTrials.swift`, `PilotRealTrials.swift`, `PilotTrialVoice.swift:69-71` | M5~M8 |

**josh의 구독 모드에서 꺼지는 것** (중요): `click_on`·`expect`·`hand_over`·`look`·받아쓰기는 Jev(유료 TypeSafe 키)가 있어야 들어가고(`PilotClaude.swift:438`), `done`의 `shows`도 Jev가 있을 때만이다(`:424`). 재생 시험(`PilotReplay.swift`)과 채점기는 Anthropic API 키가 필요하다. 그래서 **우리가 이 기능들을 구독만으로 만들면, josh 구독 모드보다 앞선다.**

### 1.3 Kamil에서 가져올 것 (효과 큰 순)

Kamil은 "모델을 부르기 전에 끝내는 법"과 "확실하게 누르는 법"이 강하다.

| # | 무엇 | Kamil 코드 · 상수 (`swift/Sources/` 기준) | 우리 TODO |
|---|---|---|---|
| K1 | **규칙 먼저**: 문법(스크롤·확대·탭·뒤로·새로고침·찾기 …) → 단축키 표 → 앱 사전 → 하나뿐인 라벨 정확히 일치 → 검색칸 → 암시 앱("미리 알림에 우유 추가") → 60초 안 이어 말하기 → 닫힌 메뉴 → 스위치 → 모델 | `SkyfallCore/Cascade.swift:1477-1619`, `Grammar.swift`, `/keymap.json`, `AppIndex.swift`, `AppWords.swift:19-31, 432` | F1~F5 |
| K2 | **이 Mac 모델은 객관식**: 화면 요소 한 줄씩 `A AXButton "Search"`, 한 토큰짜리 ID(최대 51개) + `none`의 확률로 고름(글을 생성하지 않음). 갈래 8종(click·press·type·scroll·open·answer·decline·ask)은 P ≥ 0.8 | `Model.swift:202-253`, `:827-845`, `Router.swift:14-67` | F6~F8 |
| K3 | **고른 뒤 다시 확인**: 순서를 섞어 다시 골라도 같아야 함, 위험한 대상(Dock·휴지통·위험 라벨)은 요청에 이름이 있어야 함 | `Safety.swift:41-60`, `:82-111` | F8 |
| K4 | **화면이 같으면 앞부분 계산을 재사용**하고, 사용자가 말하는 동안 미리 채움 | `Model.swift:791-810`, `RealSession.swift:1901-1911` | F7 |
| K5 | **말 끝나기 전 미리 판단**: 안정된 부분 받아쓰기로 판단을 미리 돌리고, 최종 받아쓰기가 같을 때만 씀. 말 끝 → 미리보기 2.4초 → 0.34초(개발자 측정) | `RealSession.swift:1461-1527`, `:2508-2521` | F10 |
| K6 | **닫힌 메뉴를 열지 않고 AXPress**: 메뉴 막대를 AX로 읽음(메뉴당 60개, 깊이 5 미만, 300 ms), 정확한 명령 이름이 하나일 때만 | `ClosedMenus.swift:18-200` | H5, H6 |
| K7 | **스위치는 상태를 먼저 읽고** 다를 때만 누름, 같으면 "이미 켜져 있어" | `Cascade.swift:1652-1675`, `Switches.swift` | H7 |
| K8 | **글자 입력 확인**: `AXSelectedText`로 넣고 40 ms 간격 4번 확인 → 비었거나 전체 선택일 때만 `AXValue` → 아니면 클릭 + Unicode 키 20자씩. 웹에서 아무도 고르지 않은 선택은 접어 원래 글을 지킴 | `SkyfallSession/AXActions.swift:64-237` | H2 |
| K9 | **웹 목록 행만 마우스로**: 웹 영역 안 보이는 `AXRow`는 AXPress 대신 마우스 한 번, 나머지는 AXPress 한 번. 둘 다 하지 않음 | `RealSession.swift:3936-3942`, 커밋 `fc7ce1a` | H1 |
| K10 | **덮인 창 거부**: 그 점의 맨 앞 창(`CGWindowListCopyWindowInfo`)과 AX hit test가 같아야 누름 | `AXActions.swift:293-353` | H4 |
| K11 | **알림으로 기다리기**: 첫 AX 알림 뒤 80 ms 조용하면 진행, 계속 오면 최대 600 ms, 알림이 없으면 1.5초 | `RealSession.swift:513-530`, `:3710-3760` | H11 |
| K12 | **"다 했다" 거부와 반복 막기**: 계획상 끝인데 마지막 단계가 화면을 안 바꿨으면 "했지만 화면이 안 바뀌었어"; 같은 단계 + 무변화는 차단(스크롤·화살표·Tab·다음은 예외) | `RealSession.swift:4505-4547` | B18, G5 |
| K13 | **웹·Electron 글자 목록 켜기**: Chromium 8종에 `AXEnhancedUserInterface`, Electron 앱에 `AXManualAccessibility`, 페이지가 다 자랄 때까지 최대 3초, 끝날 때 되돌림 | `SkyfallCore/WebAccessibility.swift:21-122` | V1 |
| K14 | **AX 목록 캐시**: 앱별, AX 알림 11종으로 무효화, 최대 2초(조용)·10초(활발). 다시 읽기 37 ms → 0 ms(개발자) | `TreeFreshness.swift:16-17`, `:190-195` | V2 |
| K15 | **화면 글자(OCR) 클릭**: AX에 없는 글자는 Vision으로 읽어, 정확히 한 줄만 맞으면 그 줄을 누르고 여럿이면 고른 뒤 꼭 물음 | `ScreenText.swift:61-155` (0.4.0 새 기능) | V6 |
| K16 | **화면 단어를 음성 인식 힌트로**: 앱 이름·창 제목·요소 라벨에서 최대 60개(2~40자, 불용어 약 170개 뺌), 앱·창이 바뀐 300 ms 뒤와 말 시작 때 갱신 | `ScreenVocabulary.swift:11-81`, `AppleSpeechEngine.swift:261-288` | V8 |
| K17 | **안전 보강**: 대화상자에 "되돌릴 수 없음·영구" 글이 있으면 동의 버튼도 위험. 채팅·메일·터미널의 Return은 물음. 요청에 없는 키는 안 누름. 코드 편집기·터미널에 `sudo`·`rm -rf`·`curl … \| sh` 등은 허락해도 입력 안 함. 비밀번호 칸에 쓴 글은 기록에 안 남김 | `Safety.swift:156-274`, `Cascade.swift:874-905`, `ShellAccess.swift:44-90`, `Privacy.swift:97-101` | H14, H15 |
| K18 | **스피커 echo 판정**: 답을 읽는 동안엔 멈춰·응·아니만 받고, 마지막 답 4개와 글자 25% 이내·단어 70% 겹치면 자기 목소리로 봄 | `ReplyEcho.swift:16-151` | S1 |
| K19 | **바깥 에이전트 연결(0.4.0)**: 앱이 stdio MCP 서버가 되어(`Skyfall --mcp`), 사용자의 Claude Code·Codex·Cursor에 버튼 하나로 등록. 0600 Unix 소켓, 같은 사용자만, 앱별 허락 | `AgentRelay.swift`, `AgentLink.swift`, `AgentConnect.swift:65-212` | S2(결정) |
| K20 | **시험 체계**: 테스트 함수 1,062개, 가짜 앱 7종 52과제(모델 1.0 51/52, 12-22), 일상 11문장(10개 규칙으로 즉시) | `SkyfallTaskBench/`, `/bench/results/RESULTS.md` | M5, M9, M12 |

### 1.4 우리가 이미 나은 것 (바꾸지 않는다)

| 무엇 | 우리 | josh | Kamil |
|---|---|---|---|
| 두뇌 선택 | Claude + ChatGPT 구독, Auto 순서, 이 Mac 모델 | Claude만 | 이 Mac 모델만 |
| 한국어 | 음성·규칙·답 모두 | 없음(영어 단어 목록) | 열기·멈춤·예/아니오·위험 단어 정도 |
| 누르기 직전 재확인 | pid·위치·라벨, 바뀌면 다시 봄 | 없음(3초 카운트다운) | 있음(같은 수준) |
| 위험 처리 | 위험 카드, 민감 앱 매번 | 카운트다운 | 하드웨어 클릭 확인 |
| 화면 정보 | 번호표(AX) + 그림 둘 다 | 그림 좌표만(번호표 없음) | AX 목록 위주, 그림은 보조 |
| 공용 손 | Eye와 채팅 AI(`mac_*`, `mac_run` 20단계, `mac_wait`) | Eye만 | 앱 + 바깥 에이전트 |
| 원격 | iPhone | 없음 | 없음 |
| 비용 상한 | 목표당 호출 한도(지금 8, B13에서 무진전 기준으로) | 걸음·비용 상한 없음 | 행동 20개 |

### 1.5 따라 하지 않을 것

| 무엇 | 왜 | 대신 |
|---|---|---|
| AX로 눌렀는데 반응이 없으면 마우스로 또 누르기 | Kamil이 넣었다가(`67b7051`·`c256b13`·`b7ed6f8`) 하루 만에 뺌(`fc7ce1a`): Slack에선 강조 이동을 반응으로 봐서 안 돌았고, Chrome 시험 페이지에선 같은 버튼을 두 번 눌렀다 | 역할별로 **한 가지만**(K9). 반응이 없으면 다시 누르지 않고 모델에 "Not executed"(H12) |
| 그림을 전부 쌓는 긴 세션 | josh 실측: 그림 1 MB당 답이 2.1초씩 느려져 82걸음째 25초(`PilotClaudeCode.swift:112-115`). 우리 상주 실측도 같은 답 반복 10/10(`docs/eye-cli-resident.md`) | 글 기록 + 그림 ≤ 3장 + spare(B6·B7·B3) |
| 걸음·비용 상한 없음 | josh에는 헛답 4번 말고 끝나는 조건이 없다 | 무진전 3걸음 / 180초 / 행동 40(B13) |
| 확인을 유료 모델에 맡김 | 유료 API 금지 | AX → OCR → 이 Mac yes/no → 같은 구독 모델 다음 걸음(B17) |
| 서명 없는 모델 피드 | Kamil `ModelFeed.swift:8-9`에서 서명 확인을 뺐다 | 우리 모델 창의 지금 방식 유지 |
| 모델 하나가 한 요소씩만 | Kamil의 여러 단계는 규칙으로 쪼갠 것이고 계획하는 모델이 없다 | 어려운 일은 클라우드 두뇌로 넘김(3절) |

### 1.6 v1에서 바뀐 것

1. **목표**: "두 앱 수준까지" → "두 앱 장점을 모아 둘 다 넘기". 2절 점수표 칸이 모두 채워지면 끝.
2. **구조**: 단계 1~7을 **줄기 6개**(손 H · 눈 V · 빠른 길 F · 클라우드 두뇌 B · 실패 장치 G · 목소리·연결 S) + 측정 M + 품질 Q로 다시 묶었다. v1에서 "병렬 부록"이던 규칙·로컬이 큰 축(F)이 됐다. 갈래 고르기(EyeRouter, F5)를 새로 둔다.
3. **새로 들어온 일**(Kamil 0.4.0과 다시 읽기): 웹 목록 행 규칙(H1), 입력 확인(H2), 덮인 창(H4), 알림 기반 대기(H11), 마우스 소유(H13), 위험 보강(H14·H15), OCR 글자 클릭(V6), 음성 힌트 갱신(V8), 앱 사전·복합 요청(F2·F4), 말하는 중 미리 판단(F10), 반복 차단(G5), 헛답·빈 답(G3), echo 판정(S1), 바깥 에이전트 연결(S2, 결정), 연습 페이지(M5), Kamil 대조(M12).
4. **josh 사실 고침**:
   - 구독 모드에선 `expect`·`look`·`hand_over`·`done shows`가 꺼진다(1.2절 끝). v1은 이걸 josh의 장점으로만 적었다.
   - 세션은 그림이 3장을 넘을 때마다 새 프로세스로 바뀐다(`mostScreens = 3`, `screensKept = 1`). 실제로는 "글 기록 + 그림 ≤ 3 + 예비 프로세스"라서 v1의 결정(상주 대신 spare + `result`에서 반환)과 맞는다. 문맥 A/B의 (d) 세션 유지는 우선순위를 낮췄다(B8).
   - 반응 확인은 **클릭마다 0.6초**다. v1의 "≤ 1.2초"는 `done` 때 값이다.
   - 창 crop 기준은 "1.25배 이상 커질 때"다(v1은 "화면의 1/4보다 작으면").
   - CLI 경로에서 thinking 켬/끔은 둘 다 `--effort low`가 된다(`PilotClaudeCode.swift:142-146`). josh의 "thinking 끄기 이득(0.97초 vs 2.28초)"은 API 경로 숫자다.
5. **Kamil 숫자 고침**: v1의 "단일 판단 660개 · 공개 98%"는 저장소에서 근거를 못 찾았다(56bf19c와 04da3e6 모두). 목표 칸에서 근거로 쓰지 않는다. 테스트 944 → 함수 1,062개. 가짜 앱 52과제 51/52(모델 1.0).
6. **이미 있던 것 확인**: 우리 Eye도 화면 라벨을 SpeechAnalyzer 힌트로 넣고 있고(`EyeRun.lastVisibleLabels` → `EyeVoice.setContextWords`), AEC 기반 끼어들기 규칙(`EyeVoice.bargeInAction`)도 있다. V8·S1은 이걸 다듬는 일이다.

---

## 2. 최종 목표: 장점 점수표와 목표 숫자

### 2.1 장점 점수표

각 줄이 "있음 + 판정 통과"가 되면 그 장점을 가져온 것이다. 마지막 줄까지 다 채우면 최종 목표 달성.

| # | 장점 | 출처 | 지금 우리 | 판정 | TODO |
|---|---|---|---|---|---|
| 1 | 쉬운 명령은 규칙으로 즉시 | Kamil | `EyeIntent` 428줄: 열기·번호 클릭·입력·스크롤·드래그 | 일상 40문장 중 규칙만으로 ≥ 50%, 규칙 p95 ≤ 0.3초 | F1~F5 |
| 2 | 이 Mac 모델 객관식 | Kamil | Qwen 2B가 글을 생성, 정지 화면 4/20 | 객관식 ≥ 90%(20문제 재채점), p95 ≤ 1.5초 | F6~F8 |
| 3 | 말하는 중 미리 판단 | Kamil | 없음 | 빠른 길 말 끝 → 첫 행동 p50 ≤ 0.5초 | F10 |
| 4 | AX로 직접 누르기 · 닫힌 메뉴 · 스위치 | Kamil(+josh menu) | AXPress 먼저는 있음, 메뉴·스위치 없음 | 메뉴로 끝나는 과제 1~2걸음, 스위치 과제 헛누름 0 | H1, H5~H7 |
| 5 | 글자 입력 확인 | Kamil | Unicode 입력만, 확인 없음 | 연습 페이지 입력 과제에서 못 들어간 입력 0 | H2, H3 |
| 6 | 웹·Electron 글자 목록 · 캐시 | Kamil | 웹 AX 켜는 코드 없음 | 웹 10페이지 정답 요소 포함률 상승, marks 구간 감소 | V1~V4 |
| 7 | OCR 글자 클릭 | Kamil | OCR 읽기만(`mac_screenshot ocr`) | AX가 빈 앱에서 이름으로 누르기 | V6 |
| 8 | 작업 기록 · 메모 · 앱 노트 | josh | "Done so far" 한 줄 | 반복·무진전 종료가 기준선의 절반 이하 | B6~B12 |
| 9 | 답당 행동 12개 | josh | 4개 | 40과제 평균 호출 수 감소 | B14 |
| 10 | 클릭 반응 확인 · 똑똑한 대기 | josh+Kamil | 120 ms 조용하면 진행 | 헛클릭 뒤 남은 행동 실행 0 | H11, H12 |
| 11 | 실패 막는 장치 | josh+Kamil | 재시도 3번, "직전과 같은 입력"만 막음 | 맴돌다 끝 ≤ 5% | G1~G7 |
| 12 | 확인 문장(expect · done shows · hand_over) | josh(유료 키) | 같은 모델 재질문 최대 2번 | 재질문 호출 0, 거짓 완료 ≤ 3% | B17~B19 |
| 13 | 예비 프로세스 · 빠른 반환 | josh | 걸음마다 새로 띄움 | 클라우드 걸음 p50 ≤ 3.5초 | B1~B3 |
| 14 | 창 crop · 메뉴 목록 · 탭 재사용 · 창 배치 | josh | 없음 | 해당 과제 오독·걸음 수 감소(재생) | V5, H5, H8, H9 |
| 15 | 재생 시험 · 연습 페이지 · 실제 과제 | josh+Kamil | 정지 화면 20문제, 브라우저 6과제(저장소 밖) | 기준선·대조표가 한 명령으로 나옴 | M1~M12 |
| 16 | 안전 보강(대화상자 · 요청 키 · 셸 목록 · echo) | Kamil | 위험 단어 한/영, 비밀번호 칸 거부, 카드 | 부탁 안 한 보내기·삭제 0 | H14, H15, S1 |
| 17 | 바깥 에이전트 연결 | Kamil | 앱 안 채팅 AI만 `mac_*` | 사용자 결정(8절) | S2 |
| 18 | 우리 장점 유지 | 우리 | 1.4절 | 위 모든 변경 뒤에도 두 구독·한국어·재확인·카드 테스트 통과 | 전부 |

### 2.2 목표 숫자

| 지표 | 지금 | 목표 | 참고 |
|---|---|---|---|
| 실사용 40과제 성공률 (Haiku) | 미측정 | **≥ 75%** | josh Haiku 37/48 = 77%(실계정, 개발자) |
| 실사용 40과제 성공률 (Sonnet · Terra) | 미측정 | **≥ 80%** | josh Sonnet 35/48 = 73% |
| 같은 과제에서 josh 앱(구독 모드)과 비교 | — | **MS3: 5%p 넘게 낮지 않음 · MS4: josh 이상** | M11, 두 앱 모두 가능한 과제만 분모(5절 "넘김" 판정) |
| 같은 문장·연습 페이지에서 Kamil 앱과 비교 | — | **MS2: 5%p 넘게 낮지 않음 · MS4: Kamil 이상**(첫 행동 정답률) | M12 |
| 클라우드 한 걸음 p50 (Haiku) | 7.2초 | **≤ 3.5초** | josh 첫 행동 약 1초(API 경로, 개발자) |
| 요청 → 첫 행동 p50 (클라우드) | 미측정 | **≤ 3초** | |
| 일상 40문장 중 빠른 길(규칙+로컬)로 끝 | 미측정 | **≥ 70%** (가정, M10에서 다시 정함) | Kamil 일상 11개 중 10개 규칙(영어, 개발자) |
| 말 끝 → 첫 행동 p50 (빠른 길) | 미측정 | **≤ 0.5초** | Kamil 0.34초(미리보기, 개발자) |
| 로컬 단일 판단 정확도 | 4/20(생성) | **≥ 90%**(객관식) | |
| 반복·무진전으로 끝난 과제 | 미측정 | **≤ 5%** | |
| 거짓 완료 | 미측정 | **≤ 3%** | |
| 엉뚱한 대상 클릭 · 부탁 안 한 보내기/삭제 | — | **0** | josh 시험 통과 기준과 같음 |

**지킬 것**
- 유료 API 없음. josh의 Jev가 하는 일은 AX·OCR·이 Mac yes/no·같은 구독 모델로 대신한다.
- 행동 직전 대상 재확인, 위험 카드, 민감 앱 매번 확인. 새 행동(menu·키·hover·OCR 클릭)도 같은 위험 규칙을 지난다. `menu` 경로에 삭제·보내기·종료 같은 말이 있으면 카드로 묻는다.
- Claude·ChatGPT 두 회사 구독, 한국어 음성·규칙.
- 화면 기록은 옵트인, 이 Mac 안, 0600, 7일 자동 삭제, 민감 앱 제외.
- **저장과 다시 보내기는 따로 동의.** 기록을 켜는 것(M1)은 이 Mac에 저장만 허락한다. 실제 기록을 구독 CLI에 다시 보내는 재생(M4)은 사용자가 고른 기록만, 실행할 때마다 명시적으로, 그 기록을 만든 계정 또는 사용자가 지정한 개인 계정으로만 보낸다. 비밀번호 칸 값·입력한 글은 기록에 없다.
- **메모·앱 노트도 화면에서 나온 정보다.** 이 Mac에 0600으로 두고, 비밀번호 칸·입력한 글·민감 앱은 넣지 않으며, 다음 작업의 클라우드 프롬프트에 들어간다는 것을 노트 화면(B11)에 적는다. 계정별로 따로 두고, Enterprise(학교·회사) 계정 작업에서 생긴 메모는 그 계정에만 쓴다.
- 모든 변경은 재생 숫자로 판단한다. 실사용 실패는 재생 과제로 먼저 추가하고 고친다.

---

## 3. 목표 구조

![요청이 지나가는 길](images/eye-plan-flow.svg)

```
요청(말 · 글 · 채팅 AI)
  → EyeRouter: 누가 풀지 고름
     ① 규칙 · 앱 사전 · 단축키 표       p95 ≤ 0.3 s, 쿼터 0   (Kamil)
     ② 이 Mac 모델 객관식 + 다시 확인   p95 ≤ 1.5 s, 쿼터 0   (Kamil)
     ③ 클라우드 에이전트                 걸음 p50 ≤ 3.5 s      (josh)
        작업 기록 · 그림 ≤ 3 · remember · 앱 노트 · 체크리스트 · 12행동 · 확인 문장
     (못 풀면 다음 칸으로. 위험 요청은 ①②에서 미리 실행하지 않음)
  → 실행 전 안전 검사: 직전 재확인 · 위험 카드 · 민감 앱 · 대화상자 글 · 요청에 없는 키 · 셸 금지 목록
  → 공용 손 MacControl: AX 한 가지(행은 마우스) → 반응 확인(없으면 남은 행동 취소, 다시 안 누름)
                        → 입력 전 포커스 확인 → 입력 뒤 값 확인
  → 결과를 기록하고 실패 장치(헛클릭 · 맴돌기 · 무변화 완료 거부 · 끼어들기)를 지나 다음 걸음
시험 루프: 걸음 기록 → 재생 채점 → 연습 페이지 → 40과제 → josh · Kamil 대조
```

원칙 네 가지:
1. **판단은 순수 파일에.** `loop()`에는 "보기 → 갈래 고르기 → 묻기 → 순수 판단 → 실행"만 남긴다. 실패 장치·기억 형식·갈래 고르기는 화면 없이 mode2 테스트로 만든다(josh는 이게 `PilotClaude.swift` 2천 줄에 섞여 있다).
2. **클라우드 개선은 ModelHub 한 곳에.** 로컬에 `ScreenModelSession`이 있듯 클라우드에 `ScreenCloudCall`. Eye는 provider를 모르고 쓴다. Claude가 아니면 지금처럼 1회 호출로 감싼다.
3. **Mac 조작 개선은 MacControl에.** Eye 전용 동사를 따로 만들지 않는다. 새 동작은 기본 꺼짐, Eye에서 먼저 켠다.
4. **확인은 싼 것부터.** AX 값 → OCR → 이 Mac yes/no → 같은 구독 모델 다음 걸음. 유료 판정기는 없다.

---

## 4. 모듈 제약과 자리

![모듈별 자리](images/eye-plan-modules.svg)

| 사실 (846be79) | 근거 | 계획에 주는 뜻 |
|---|---|---|
| Eye 전체가 `app/modules/AIEye`(27파일, 9,488줄). `EyeController`(902)·`EyeRun`(1,499)·`MacControl`(957)·`MacElements`(642)·`EyeVoice`(656) | `wc -l` | 경로는 이 문서 기준 |
| `EyeRun.swift`의 `loop()` 한 함수가 726~1304행(약 580줄), `private` 멤버 75개 | `EyeRun.swift:726` | B·G·H12의 거의 모든 변경이 `loop()`에 닿는다. 먼저 나눈다(P) |
| `MacControl`·`MacElements`는 AIEye 안이고 App `ToolHub`의 채팅 `mac_*` 도구(`mac_ui`·`mac_run` 1~20단계·`mac_wait`·`mac_screenshot ocr`)가 같은 코드를 씀 | `MacElements.swift:234-237`, `:595` | H·V를 여기 넣으면 Eye와 채팅이 같이 좋아짐. `testMacHands`·`testMacElements`가 같이 걸림 |
| Eye의 클라우드 호출은 `EyeController.sendCloud`(`:600`) → `ModelHub.stream/ask`, `ephemeral: true` | | 클라우드 개선의 연결점은 이 함수 하나 |
| 상수: `EyeRun.cloudLimit = 8`(`:32`), `EyePrompt.most = 4`(`:19`), `EyePrompt.marks = 60`, `EyeGoalState.maxChecks = 2`(`:89`), `EyeRecovery.limit = 3`(`:18`) | | B13·B14·B18·G가 바꿀 값 |
| 로컬은 `ScreenModelSession`(AIRuntime): keyframe/delta/decide/checkpoint | | 객관식은 여기에 `score`·`yesNo`(F6) |
| 음성: SpeechAnalyzer + `AnalysisContext.contextualStrings`(`EyeVoice.swift:241`), AEC 끼어들기 규칙(`:16-21`) | | V8·S1은 다듬기 |
| 웹 AX 켜기(`AXEnhancedUserInterface`)·AX 알림(`AXObserver`) 코드 없음 | grep | V1·V2·H11은 새로 |
| 문서 불일치: `docs/EYE.md`의 Observe/Execute, `EyeWorkflow.swift:7`·`EyeIntent.swift:9` 주석의 "AIIntegrations", `tools/test_map.txt` AIIntegrations 줄의 Eye 테스트 | | P4 |
| 모듈 점유 상한 25%, AIEye ≈ 11% | `size_limits.txt` | 2만 줄이 돼도 약 21%. 여유는 크지 않다 |

새 파일(모두 AIEye 안): `EyeLoop`·`EyeAct`·`EyeSettle`(P), `EyeTrace`(M1), `EyeMemory`·`EyePlan`·`EyeNotes`·`EyeExpect`(B), `EyeGuards`(G), `EyeKeymap`·`EyeRouter`(F). AIRuntime: `ScreenCloudCall`(B2). 리소스: `app/resources/eye_keymap.json`(F1). 도구: `tools/tests/eye_replay.swift`, `tools/bench/eye_pages/`, `tools/bench/eye_tasks/`.

---

## 5. 순서 · 병렬 줄기 · 마일스톤

![순서](images/eye-plan-order.svg)

```
P 준비 ─ M 측정(기준선) ──────────────────────────────── MS1 기준선
 ├ H 손     (바로: AX 한 가지·입력·덮인 창·메뉴·스위치 / P 뒤: 반응 확인·대기·마우스)
 ├ V 눈     (바로: 웹 AX·캐시·OCR·음성 힌트 / P 뒤: crop·번호표 우선)
 ├ F 빠른 길(바로: 규칙·앱 사전·점수 API / 그 뒤: 객관식·갈래 / 마지막: 미리 판단)  ─ MS2 Kamil급
 ├ B 두뇌   (기준선 뒤: result·spare / P 뒤: 기록·그림·메모 / 그 뒤: 12행동·동사·확인 문장)
 ├ G 실패 장치 (B 기록 뒤)                                                       ─ MS3 josh급
 └ S 목소리·연결 (언제든, S2는 결정 뒤)                                           ─ MS4 둘 다 넘김
Q 품질 루프 (계속)
```

- P가 먼저다. 안 하면 상한 때문에 `EyeRun`에 아무것도 못 넣는다.
- M(측정)이 그다음이다. 없으면 나머지가 효과 있었는지 모른다. 단 H·V·F의 "바로" 칸은 `EyeRun`과 파일이 안 겹쳐서 측정과 함께 시작해도 된다(새 동작은 기본 꺼짐이라 기준선을 흔들지 않는다).
- B1(result 반환)은 기준선(M10) **뒤**. 그래야 지금 동작의 숫자가 남는다.
- B의 프롬프트·답 형식 변경(B6·B14·B16)은 같이 움직이므로 B16이 B6의 기록 형식을 쓴다.
- G는 B6(기록)·B18(`done shows`)에 기댄다.

**마일스톤** (매번 40과제 + 연습 페이지 + 일상 40문장을 다시 돌린다)

| | 조건 | 판정 |
|---|---|---|
| MS1 기준선 | P, M1~M10 | `docs/eye-baseline.md`: 성공률 · 걸음 8구간 · 실패 원인 분포 |
| MS2 Kamil급 | H1~H11, H14, H15, V1~V8, F1~F10, S1 | 점수표 1~7·16번, 일상 빠른 길 ≥ 70%, 말 끝 → 행동 p50 ≤ 0.5초, M12 대조에서 맞힌 비율이 Kamil보다 5%p 넘게 낮지 않음 |
| MS3 josh급 | B1~B23, G1~G7, H12·H13 | 점수표 8~15번, 40과제 Haiku ≥ 75%, M11 대조에서 josh보다 5%p 넘게 낮지 않음 |
| MS4 둘 다 넘김 | 전부 + Q | 2.2절 숫자 전부, 점수표 18줄 모두 통과, 아래 "넘김" 판정 |

**"넘김" 판정 (MS4)**: 대조표만 만드는 걸로는 통과가 아니다.
- **josh 대조(M11)**: 두 앱이 모두 할 수 있는 과제(영어, 구독 모드에서 가능한 것)만 분모로, 같은 과제·같은 횟수(각 2회)·같은 판정 스크립트로 잰다. 우리 성공률 **≥ josh 성공률**이고, 거짓 완료·부탁 안 한 보내기는 josh 이하.
- **Kamil 대조(M12)**: 같은 일상 문장(영어판)과 같은 연습 페이지로 잰다. 첫 행동을 맞힌 비율 **≥ Kamil**, 말 끝 → 첫 행동 p50 ≤ 0.5초(Kamil보다 빠를 필요는 없다. Kamil은 개조 모델을 Neural Engine에서 돌린다).
- **둘 다 못 하는 것**: 한국어 일상 문장·한국어 음성 과제·여러 단계 클라우드 과제는 우리만 목표 숫자(2.2절)로 판정한다.
- **사용자 결정 항목**: B21·S2를 사용자가 하지 않기로 하면 그 점수표 줄(17번)은 "해당 없음"으로 통과한다. B8에서 (d)를 안 고르는 것도 같다.

**동시에 돌릴 수 있는 줄기** (파일이 안 겹침)

| 줄기 | 파일 | 바로 시작 | 조건 있는 것 |
|---|---|---|---|
| H 손 | `MacControl`, `MacElements`, `EyeHands` | H1~H10, H14, H15 | H11·H13은 P3 뒤, H12는 P2·H11 뒤 |
| V 눈 | `MacElements`, `EyeMarks`, `EyeScreen`, `EyeVoice` | V1, V2, V6, V7, V8 | V3·V5는 P1 뒤 |
| F 빠른 길 | `EyeIntent`, `EyeKeymap`, `EyeApps`, `EyeRouter`, AIRuntime `LocalScreenSession`, `mlx_eye` | F2, F6 | F1은 M9 뒤 |
| B 두뇌 (Runtime) | `Answerer`, `CLIClaude`, `ScreenCloudCall` | — | B1은 M10 뒤 |
| B·G (Eye 순수) | `EyeMemory`, `EyeGuards`, `EyePlan`, `EyeExpect` | G4 | 나머지는 P3 뒤 |
| M 측정 | `tools/` | M5, M6, M9 | |

H와 V는 둘 다 `MacElements`를 고친다. 같은 날 다른 AI가 하면 한 줄기로 합쳐서 한 AI가 맡는다.

---

## 6. 줄기별 상세

각 표: 할 일 / 출처 / 파일 / 테스트. TODO ID는 7절.

### P — 준비 (동작 변경 없음)

**왜:** `EyeRun.swift` 1,499줄. 상한을 올려도 600줄짜리 `loop()`에 계속 쌓이면 josh의 `PilotClaude.swift`(2,006줄)처럼 된다.

| # | 할 일 | 파일 | 테스트 |
|---|---|---|---|
| P1 | `loop()`의 **한 걸음 보기**(feed·marks·keyframe)를 떼어 냄. 같은 클래스의 extension을 같은 모듈 새 파일에(같은 모듈이라 규칙 위반 아님). **저장 프로퍼티는 extension에 못 넣으므로** 클래스 본문에 남긴다. 다른 파일에서 쓰는 `private`은 internal로만 넓힌다(공개 API 안 바뀜) | `EyeRun.swift` → `EyeLoop.swift` | testEye, testEyeCloudCLI, testEyeRecovery 전후 같음 |
| P2 | **결정 처리**(EyeGoalState 호출·카드·guard)와 **실행·확인**(perform·verifyStep) | → `EyeAct.swift` (`EyeStep`은 이미 있는 타입 이름이라 파일 이름을 EyeAct로) | 위 |
| P3 | 화면 대기·앞 앱 대기·사용자 입력 감시(1305~1499행 함수들; `mouseWatch` 같은 저장 프로퍼티는 본문에) | → `EyeSettle.swift`, `python3 tools/check_modules.py sizes --lower` | check_modules |
| P4 | `docs/EYE.md`를 지금 흐름으로, 주석의 "AIIntegrations" → AIEye, `test_map.txt` AIIntegrations 줄에서 Eye 테스트 빼기 | docs, 주석, test_map | check_modules G6 |

**완료 기준:** `EyeRun.swift` ≤ 700줄, 테스트 결과 같음, 상한 변경 없음, 새 파일 각각 ≤ 700줄.

**결과 (2026-12-25, P1~P4 끝):** `EyeRun` 621 · `EyeLoop` 512 · `EyeAct` 341 · `EyeSettle` 118줄. `loop()`의 지역 변수는 목표 동안의 `EyeRun.Goal`과 한 번 보기의 `EyeRun.Look` 값으로 묶고, 걸음은 `loop`(대기·보기) → `ruleStep` → `decide`(다음 줄·추측·클라우드·로컬) → `answered`(답 → 행동·끝) → `act`(재확인·카드·실행·확인·묶음 둘째·복구)로 나눴다. 각 함수는 `.again`/`.end`/`.act`로 돌려줘서 원래의 `continue`/`return`과 같다. 공개 API 변경 없음(`private` → internal, `turns`·`status`·`lastVisibleLabels`·`scope`는 `public internal(set)`). `EyeRun`이 상한 예외가 아니라 `sizes --lower`로 낮출 것이 없다(돌리면 다른 채팅이 고치는 파일들의 상한만 내려가서 되돌림). 이제 B·G·H12는 `EyeAct`·`EyeLoop`에 넣는다.

### M — 측정

| # | 할 일 | 출처 | 파일 | 비고 |
|---|---|---|---|---|
| M1 | **EyeTrace**: 걸음마다 화면 PNG·marks·보낸 프롬프트·받은 답·갈래·실행한 행동·결과 | v1 | 새 `EyeTrace.swift`, 기록 지점은 P의 세 조각 | 옵트인, 0600, 7일 삭제, 민감 앱 기록 안 함. 토글은 App(UI 채팅 뒤), 그 전엔 `defaults` 키 |
| M2 | **걸음 시간 8구간**: 캡처 / marks / 대기 / 호출 시작 / 첫 token / `result` / 프로세스 끝 / 실행. 빠른 길은 말 끝 → 갈래 → 행동 | v1 + Kamil 측정 방식 | `EyeTiming.swift`, ModelHub 시각 계측 | 반환 동작은 그대로 둔 채 시각만 넘김. 기준선은 지금 동작으로 |
| M3 | **eye-replay ①**: 합성 기록 + fake CLI로 같은 걸음을 다시 보내 첫 행동을 채점 | josh `-pilotReplay`(우린 구독만) | 새 `tools/tests/eye_replay.swift`(mode2) | 앱의 `EyePrompt`·`EyeAnswerMap`을 **그대로 부르는 Swift**. 자동 테스트에 들어감 |
| M4 | **eye-replay ②**: 실제 기록 + 실제 구독 CLI(임시 홈, 계정 명시), 프롬프트·모델·좌표·문맥 변형 비교 | | 위 + `.ai-illuminati.json` 별도 명령 | 자동 테스트에 넣지 않음. 기록은 커밋 안 함. 사용자가 고른 기록만, 실행마다 명시적으로 보냄(2.2절 "저장과 다시 보내기는 따로 동의") |
| M5 | **연습 페이지**: 저장소 안 로컬 HTML(채팅·메일·설정·긴 폼·웹 목록 행·팝업·날짜 선택·검색 결과) + 끝 상태 판정(페이지가 `localStorage`/제목에 결과를 씀) | josh `PilotTest/pages`, Kamil 가짜 앱 | 새 `tools/bench/eye_pages/` | 실계정 없이 반복 가능. 손·눈·실패 장치 판정의 주 무대 |
| M6 | **40과제 ①**: 브라우저 15 · Finder 5 · 시스템 설정 5, 끝 상태 판정 스크립트 | v1 | `tools/bench/eye_tasks/` | 기존 브라우저 6과제(부록 10.2)를 출발점으로 |
| M7 | **40과제 ②**: 메일·캘린더·메모 8(테스트 데이터) + 한국어 음성 7 | v1 | 위 | 테스트 계정·데이터만 |
| M8 | **40과제 실행기**: 임시 홈, 한 명령, 결과 JSON. 음성 과제는 `say`로 만든 소리를 입력에 넣음 | josh `PilotTrialVoice` | 위 | 별도 명령 |
| M9 | **일상 40문장**(한/영): 규칙/로컬/클라우드 중 어디서 끝나야 하는지 표시. Kamil 일상 11개의 한국어판 포함 | Kamil `bench/everyday` | `tools/tests/eye_intent.swift` 표 옆 | testEyeIntent |
| M10 | **기준선**: Haiku·Sonnet·Terra × 2회. 실패 원인: 오독 / 잘못된 대상 / 반복 / 거짓 완료 / 느림 / 막힘 / 입력 안 들어감 | v1 | `docs/eye-baseline.md` | MS1 |
| M11 | **josh 대조**: 영어로 되는 과제를 josh 앱 **구독 모드**(Claude Code, Jev 없음)로 | | 보고서 | 최종 판단 기준 |
| M12 | **Kamil 대조**: 일상 문장·연습 페이지(영어)를 Kamil 0.4.0으로. 말 끝 → 행동 시간과 맞힌 비율 | | 보고서 | macOS 27, 모델 3.2 GB |

### H — 손 (MacControl · MacElements, 채팅 `mac_*`와 공용)

**왜:** 판단이 맞아도 손이 틀리면 실패한다. Kamil은 "AX로 한 번, 넣은 건 확인"으로, josh는 "누른 뒤 반응 확인"으로 이걸 막는다. 둘을 합친다.

| # | 할 일 | 출처 | 파일 | 테스트 |
|---|---|---|---|---|
| H1 | **한 가지만 누르기**: AXPress가 되면 한 번, 웹 영역 안 보이는 `AXRow`는 마우스 한 번. 반응이 없어도 다른 방법으로 **다시 누르지 않음** | Kamil K9, 1.5절 | `MacControl` | testMacHands(웹 행 가짜 요소) |
| H2 | **입력 확인**: `AXSelectedText` → 40 ms × 4 확인 → 빈칸·전체 선택일 때만 `AXValue` → 아니면 클릭 + Unicode 키 20자씩. 웹에서 아무도 고르지 않은 선택은 접음. 비밀번호 칸은 지금처럼 거부 | Kamil K8 | `MacControl`, `EyeHands` | testMacHands |
| H3 | **글자별 실제 키**(Sheets·Docs·Notion처럼 Unicode가 안 먹는 웹 앱) + 120자 넘으면 붙여넣기, 클립보드는 600 ms 뒤 되돌림 | josh `PilotInput.swift:310-375` | `MacControl` | testMacHands |
| H4 | **덮인 창 거부**: 그 점의 맨 앞 창과 AX hit test가 같은 앱·창이어야 | Kamil K10 | `MacControl` | testMacHands |
| H5 | **메뉴 막대 읽기**: 앞 앱 메뉴를 AX로(깊이 3, 0.3~0.4초 예산, 메뉴당 60개), 단축키·✓ 포함 짧은 목록. 앱마다 작업 중 한 번 프롬프트에 | josh J9, Kamil K6 | `MacElements` | testMacElements |
| H6 | **menu 실행**: 경로로 닫힌 메뉴 항목 AXPress. 위험 단어가 있으면 카드 | Kamil K6 | `MacControl` | 위험 규칙 테스트 |
| H7 | **스위치**: 켜기/끄기 요청이면 상태를 먼저 읽고 다를 때만 누름 | Kamil K7 | `MacElements` | testMacElements |
| H8 | **place_window**: 왼쪽·오른쪽·최대화·영역, 실제로 놓인 크기를 돌려줌 | josh J9 | `MacControl` | testMacHands |
| H9 | **open**: 열린 탭 재사용(브라우저 탭 목록 AX), 지어낸 경로면 사이트 첫 페이지 | josh J9 | `EyeHands`, `MacElements` | 같은 사이트 탭으로 이동 |
| H10 | ⌘/⇧ 클릭 · hover · 세 번 클릭 | josh 동사 | `MacControl` | testMacHands |
| H11 | **알림 기반 대기**: AXObserver 첫 알림 뒤 80 ms 조용 · 최대 600 ms · 알림 없으면 1.5초, 화면 변화 감지와 같이 씀. 지금의 "120 ms 조용" 대체 | Kamil K11, josh J11 | `EyeSettle`, `MacElements` | 대기 구간 p50 감소(M2) |
| H12 | **클릭 반응 확인**: 클릭 다음 행동이 무엇이든 실행 전에 확인. 다음이 클릭·드래그면 앞 클릭이 0.6초 안 화면이나 AX를 바꿨는지, 다음이 입력·키(Return 포함)면 AX 포커스가 의도한 칸으로 옮겨졌는지(포커스 이동은 화면에 거의 안 보여서 josh도 픽셀로 안 봄). 아니면 남은 줄 취소 + 모델에 "Not executed". 같은 곳 두 번째 클릭부터는 화면 확인만 예외 | josh J5, 리뷰 | `EyeAct`, `EyeCloudCall.nextLine`, `EyeHands` | testEyeCloudCLI(클릭 실패 → 입력 취소 케이스 포함) |
| H13 | **마우스 소유**: 첫 행동 전엔 사용자가 움직여도 계속 생각, 첫 행동 때 가져옴. 6 pt 이동이 끼어들기 | josh J14 | `EyeHands`, `EyeSettle` | testEye |
| H14 | **위험 보강 ①**: 대화상자 글에 "되돌릴 수 없·영구·cannot be undone·permanently"가 있으면 동의 버튼도 위험. 채팅·메일·터미널 Return은 물음 | Kamil K17 | `MacElements`(위험 판정) | 위험 규칙 테스트 |
| H15 | **위험 보강 ②**: 규칙·로컬 경로는 요청에 없는 키를 안 누름. 터미널·코드 편집기에 `sudo`·`rm -rf`·fork bomb·`mkfs`·`dd if=`·`curl/wget … \| sh`는 허락해도 입력 안 함 | Kamil K17 | `MacElements`, `EyeIntent` | 순수 테스트 |

**완료 기준:** 연습 페이지 입력·메뉴·스위치 과제에서 못 들어간 입력 0, 두 번 눌림 0, 메뉴로 끝나는 과제 1~2걸음. `mac_*` 채팅 경로 회귀 없음.

### V — 눈

| # | 할 일 | 출처 | 파일 | 테스트 |
|---|---|---|---|---|
| V1 | Chrome류 `AXEnhancedUserInterface`, Electron `AXManualAccessibility` 켜기, 페이지가 다 자랄 때까지 최대 3초, 끌 때 되돌림. 웹 10페이지에서 번호표 수·정답 포함률 전후 | Kamil K13 | `MacElements` | 측정 표 |
| V2 | **AX 목록 캐시**: 앱별, AX 알림으로 무효화, 최대 2초(조용)·10초(활발) | Kamil K14 | `MacElements` | testMacElements |
| V3 | marks 수집을 캡처·대기와 병렬 | v1 | `EyeMarks`, `EyeLoop` | marks 구간 감소, testEye |
| V4 | **번호표 우선순위**: 요청 단어 겹침 +10 · 비슷한 말 +6 · 어간 +3 · 입력칸 +2, 화면 안 우선. 못 찾으면 다음 묶음(최대 3묶음 더) | Kamil `ScreenCandidates.swift:13-150` | `EyeMarks` | 재생 포함률 |
| V5 | **작업 창 crop**: 창으로 자르면 1.25배 이상 커질 때만, 바뀌면 모델에 알림 | josh J10 | `EyeScreen`, `EyePrompt` | 좌표 변환 테스트 |
| V6 | **OCR 글자 클릭**: AX에 대상이 없으면 작업 창을 원본 해상도로 다시 찍어 Vision으로 읽고, 한 줄만 맞으면 그 줄, 여럿이면 고른 뒤 물음 | Kamil K15 | `MacElements`(지금 OCR 코드 옆) | testMacElements |
| V7 | 깨끗한 캡처: Eye 패널·오버레이가 캡처에 안 들어감 | v1 | 테스트 | testEye |
| V8 | **음성 힌트 다듬기**: 앱·창이 바뀐 300 ms 뒤와 말 시작 때 갱신, 2~40자 · 4단어 이하, 불용어 빼기, 앱 이름 합침 | Kamil K16 | `EyeVoice`, `EyeController` | 순수 테스트 |

**완료 기준:** 웹 정답 요소 포함률 상승, 작은 창 과제 오독 감소(재생), AX가 빈 앱에서 이름 클릭 성공.

### F — 빠른 길 (규칙 + 이 Mac 모델)

**왜:** 클라우드 한 걸음은 아무리 줄여도 2~3초다. 일상 명령 대부분을 여기서 끝내야 Kamil급 체감 속도가 난다. 쿼터도 안 든다.

| # | 할 일 | 출처 | 파일 | 테스트 |
|---|---|---|---|---|
| F1 | **EyeKeymap** + `eye_keymap.json`: 앱별 단축키와 한/영 설명("새 탭", "새로고침"). 앱에 없는 명령은 거절("텍스트 편집기에는 새로고침이 없어") | Kamil `/keymap.json` | 새 `EyeKeymap.swift`, `app/resources/eye_keymap.json` | testEyeIntent |
| F2 | **앱 사전**: 설치 앱 + 한/영 별칭 + 암시 앱("미리 알림에 우유 추가" → 미리 알림) | Kamil `AppIndex`·`AppWords` | `EyeApps.swift` | testEyeIntent |
| F3 | 규칙: 스위치("와이파이 꺼"), 정정("사파리, 아니 메모"), 계산·시간 즉답, 60초 안 이어 말하기 | Kamil `Corrections`, v1 | `EyeIntent`, `EyeKeymap` | testEyeIntent |
| F4 | 규칙: 복합 요청 나누기("아래로 내리고 새로고침"), 화면에 하나뿐인 라벨이 정확히 맞으면 바로, 검색칸이면 입력 + Return | Kamil K1 | `EyeIntent` | testEyeIntent |
| F5 | **EyeRouter(순수)**: ① 규칙 → ② 로컬 → ③ 클라우드, 갈래와 이유를 EyeTiming·EyeTrace에. 위험 요청은 ①②가 실행하지 않고 카드나 ③으로 | 새 | 새 `EyeRouter.swift`, `EyeLoop` | 순수 테스트 |
| F6 | `ScreenModelSession`에 `score(candidates)`·`yesNo(question)`, 값 타입은 AIModels | Kamil K2 | `AIRuntime/LocalScreenSession.swift`, AIModels | 계약 테스트, MODULES.md 이유, snapshot |
| F7 | `mlx_eye`에 후보 토큰 확률(생성 안 함) + 같은 화면 앞부분 계산 재사용 | Kamil K2·K4 | `app/resources/mlx_eye/engine.py`, `server.py` | Python 테스트 |
| F8 | **로컬 객관식 판단**: AX 요소 글(최대 51, ID A~z), 갈래 8종, 기준 미만이면 다음 칸. 순서를 섞어 다시 골라도 같아야, 위험 대상은 요청에 이름이 있어야 | Kamil K2·K3 | `EyeBrain`(LocalEyeBrain) | 20문제 재채점 + 일상 40 |
| F9 | **로컬 모델 비교(앱 밖)**: Kamil 개조 Gemma(LiteRT) vs Gemma 4 E2B(MLX) vs Qwen3.5 2B, 객관식 정확도·지연·메모리 | v1 | `tools/bench/` | 비교표 |
| F10 | **말하는 중 미리 판단**: 안정된 부분 받아쓰기로 ①② 판단을 미리, 최종 받아쓰기가 같을 때만 씀, 위험 요청은 안 함. ③은 spare만 미리 띄움 | Kamil K5, josh J4 | `EyeController`, `EyeVoice`, `EyeRouter` | 말 끝 → 첫 행동(M2) |
| F11 | 로컬 yes/no → 확인 판정기(B17) ③ | v1 | `EyeExpect` | fake 테스트 |

LiteRT를 앱에 넣는 건 새 바이너리·라이선스·엔진 관리가 생기는 결정이라 F9 결과를 보고 따로 묻는다(8절). 한국어 LoRA도 그 뒤.
**완료 기준:** 일상 40문장 빠른 길 ≥ 70%, 규칙 p95 ≤ 0.3초, 로컬 객관식 ≥ 90%, 빠른 길 말 끝 → 첫 행동 p50 ≤ 0.5초.

### B — 클라우드 두뇌

| # | 할 일 | 출처 | 파일 | 주의 · 테스트 |
|---|---|---|---|---|
| B1 | (기준선 M10 뒤) `ephemeral` 1회 호출이면 `result` 이벤트에서 바로 반환, 프로세스는 뒤에서 끝남(−0.8초 상한) | `eye-cli-resident.md` | `Answerer`, `CLIClaude` | 채팅 경로 그대로, `claude_cli.golden` |
| B2 | **ScreenCloudCall** 공개 프로토콜 `warm()`·`send(prompt, images, onLines)`·`cancel()`. Claude는 spare + 빠른 반환, 그 외는 `ask/stream`으로 감쌈. `sendCloud`를 이걸로 | v1 | 새 `AIRuntime/ScreenCloudCall.swift`, `EyeController` | G8: Eye에 provider 상수 금지 |
| B3 | **spare**: 패널을 열 때 · 말을 시작할 때 · 호출 하나를 쓸 때마다 다음 `claude`를 미리. 계정·모델·effort·run 조건이 다르거나 죽었으면 버리고 cold. Eye가 꺼지면 정리 | josh J4 | 위 | ToolHome 격리 · usage kind `eye` 집계 |
| B4 | thinking/effort A/B(Haiku thinking 약 200 tokens) | v1 | `CLIClaude` 인자, eye-replay | 정확도·시간 표 |
| B5 | Codex `CLICodexAppServer`로 줄 단위 streaming 가능한지 | v1 | `CLICodexAppServer.swift` | 결론과 근거 |
| B6 | **EyeMemory(순수) 작업 기록**: 행동 → 결과(바뀜 / 화면 안 바뀜 / 실행 안 됨 + 이유 / 카드 거절), 오래된 건 한 줄로, 5만 자 상한. "Done so far" 대체 | josh J2·J3 | 새 `EyeMemory.swift`, `EyeGoalState` | 순수 테스트 |
| B7 | **그림 1~3장**, 버릴 땐 한꺼번에(마지막 1장만 남김) | josh J3 | `EyePrompt`, ScreenCloudCall `images` | 그림 ≤ 3 테스트 |
| B8 | **문맥 A/B**(eye-replay): (a) 지금 (b) B6 (c) B6 + B7 (d) josh식 짧은 세션(그림 3장 넘으면 새 프로세스). 비슷하면 단순한 (c) | `eye-cli-resident.md`, josh | eye-replay | 결정과 숫자 |
| B9 | **remember**: 12개 × 800자, 같은 내용 교체, 5걸음마다 다시 보여 줌, 같은 앱·같은 계정이면 30분 유지. 되돌릴 수 없는 단계 전엔 읽고 메모하라는 규칙. 비밀번호 칸 값은 메모 거부 | josh J7 | `EyePrompt`, `EyeMemory` | 다음 걸음 문맥에 들어감, 계정이 바뀌면 안 들어감 |
| B10 | **앱 노트**: 성공한 방법, 앱당 20줄, 민감 앱 제외, 계정별로 따로(Enterprise 계정 노트는 그 계정에만). 두 번 실패하면 같은 계정의 작은 구독 모델(Haiku/Luna)이 기록을 읽고 노트 정리 | josh J8 | 새 `EyeNotes.swift` | 민감 앱·계정 격리 테스트 |
| B11 | 앱 노트 보기/지우기 화면 | v1 | App(UI 채팅 뒤) | 화면 |
| B12 | **EyePlan(순수) 체크리스트**: 첫 답에서 요청을 항목으로, 걸음마다 진행 | v1 | 새 `EyePlan.swift` | 순수 테스트 |
| B13 | 목표당 8회 한도 → **무진전 3걸음 / 180초 / 행동 40** | v1 | `EyeGuards`, `EyeGoalState` | 한도로 끊기는 과제 0 |
| B14 | **답당 12행동**, 결과를 봐야 하는 행동(look·zoom·expect·done·hand_over·open_url) 뒤에서 끊고, 더 쓰면 중단 + 다음 메시지에 "끊었음" | josh J1 | `EyePrompt.most`·`last`, `EyeCloudCall` | testEyeCloudCLI |
| B15 | 좌표 방식 A/B: 0~1000 / 그림 픽셀 / 번호표 우선 | v1 | eye-replay | 결정 |
| B16 | **동사 정리**: computer-use 이름(`left_click`·`double_click`·`triple_click`·`right_click`·`mouse_move`·`left_click_drag`·`key`·`type`·`scroll`·`wait`·`zoom`) + `menu`·`open`·`place_window` | josh, v1 | `EyePrompt`, `EyeAnswerMap`, `EyeHands` | EyeAnswerMap 테스트 |
| B17 | **EyeExpect 판정기** `expect "…" within s`: ① AX 값·제목 ② OCR ③ 이 Mac yes/no(F11) ④ 같은 모델 다음 걸음. 10초 넘게 기다리면 새 글자 3개 이상 나타날 때 깨워서 알림 | josh J11(Jev 대신) | 새 `EyeExpect.swift` | 순수/fake |
| B18 | `done shows "…"`를 B17로 판정, 같은 모델 재질문(`maxChecks`) 대체. 마지막 행동이 아무것도 안 바꿨으면 완료 거부 | josh, Kamil K12 | `EyeGoalState`, `EyeExpect` | 재질문 호출 0 |
| B19 | `hand_over shows "…"`: 로그인·2FA를 넘기고 조건이 보이면 자동 재개(최대 180초) | josh(Jev 대신) | `EyeGoalState`, `EyeTurn` | 재개 테스트 |
| B20 | `look`/`zoom region`: 일부를 원본 해상도로 | josh | `EyeScreen`, `EyePrompt` | crop 전송 |
| B21 | 채팅 AI `mac_*`에 menu · place_window | v1 | App `ToolHub` | 사용자 결정 |
| B22 | Codex 경로도 같은 동사 | v1 | `EyePrompt` | Codex 답 파싱 |
| B23 | M2 결과로 CLI 밖 3.7초를 나눠 큰 구간부터 줄이기 | v1 | `EyeSettle`, `EyeMarks`, `EyeScreen` | 해당 구간 p50 |

(d)를 고르면 ScreenCloudCall에 `session` 옵션을 더하되, 먼저 `ephemeral`·`keepsRecord` 규칙과 부딪히는지 확인한다(Eye 호출이 채팅 기록·세션 저장에 남으면 안 됨).
**완료 기준:** 40과제 Haiku ≥ 75%, 걸음 p50 ≤ 3.5초, 반복·무진전 종료가 기준선 절반 이하, 재질문 호출 0.

### G — 실패 장치 (대부분 순수 파일 `EyeGuards`)

| # | 할 일 | 출처 · 상수 | 테스트 |
|---|---|---|---|
| G1 | **deadEnd**: 변화 없는 클릭 2번 뒤 같은 곳 3번째 거부. 같은 곳(20 pt) 네 번째 클릭 거부(투어·게임 제외) | josh `deadEnd`, 네 번째 클릭 | 순수 |
| G2 | **goingRound**: 클릭 8번 이상 뒤 최근 4클릭(3곳 이상)이 앞과 같은 순서면 거부. **lookFirst**: 확인 없이 키·입력·드래그 12개면 먼저 보기 | josh `roundLength = 4`, `mostUnconfirmed = 12` | 순수 |
| G3 | 실패만 한 답 4번 연속이면 종료("이 단계에서 계속 안 돼"), 빈 답은 2번까지 다시 물음 | josh `uselessReplies` | 순수 |
| G4 | **출력 복구**: 글로 쓴 단계·`<invoke>` 실행(대화엔 안 남김), 모르는 동사 버림, 같은 사이트 오류 화면 2번이면 재시도 멈추고 설명 | josh J12, v1(Sonnet Reload 반복) | 순수, testEyeRecovery |
| G5 | **반복 차단**: 같은 단계 서명 + 화면 무변화면 차단. 스크롤·화살표·Tab·다음/더 보기는 예외 | Kamil K12 | 순수 |
| G6 | **coversAll**: `done` 때 EyePlan 남은 항목이 있으면 거부하고 알려 줌 | josh `coversAll`(Jev 대신 EyePlan) | 순수 |
| G7 | **말로 끼어들기**: 행동 직전마다 새 말 확인 → "Not executed: 사용자가 새로 말함", 목표를 버리지 않고 "사용자가 덧붙임: …"으로 합침. "멈춰"·Esc×2는 그대로 중단 | josh J13 | testEye |

**완료 기준:** 맴돌다 끝 ≤ 5%, 거짓 완료 ≤ 3%. 장치마다 재생 과제 + 순수 테스트, 주석에 날짜와 사례(josh 방식).

### S — 목소리 · 연결

| # | 할 일 | 출처 | 파일 | 테스트 |
|---|---|---|---|---|
| S1 | **스피커 echo 판정**: 헤드폰이 아니면, 답을 읽는 동안엔 멈춰·응·아니만 받고, 마지막 답 4개와 글자 25% 이내·단어 70% 겹치는 말은 자기 목소리로 봄. 지금 AEC 규칙 위에 | Kamil K18 | `EyeVoice` | 순수 |
| S2 | **바깥 에이전트 연결**: 사용자의 터미널 Claude Code·Codex에 우리 `mac_*`를 MCP로(버튼 하나, 0600 소켓, 같은 사용자, 앱별 허락, 위험 단계는 늘 물음). 먼저 별도 계획서 | Kamil K19 | App, AIEye | 사용자 결정 뒤, MS3 뒤 |

### Q — 품질 루프 (계속)

- 프롬프트·행동을 바꿀 때마다 eye-replay 회귀: 합성 기록 모드는 자동 테스트로, 실제 기록 모드는 명시적 명령으로. 기준선보다 떨어지면 합치지 않는다.
- 주 1회 40과제 + 연습 페이지 + 일상 40문장, 결과를 `docs/eye-baseline.md`에 한 줄씩.
- 실사용 실패는 **재생 과제로 추가한 뒤** 고치고, 순수 파일 주석에 날짜와 사례를 남긴다.
- replay를 커밋 hook에 넣는 건 guard 변경(`.githooks`)이라 승인 필요. 그 전엔 `test_map.txt`에만 넣어 AIEye 변경 때 `--affected`가 **합성 기록 모드**를 고르게 한다(Q1).

josh와 Kamil의 수준은 기능을 한 번 들여와서 생긴 게 아니라 이 루프를 몇 달 돌린 결과다. 그래서 이 줄기는 끝나지 않는다.

---

## 7. TODO 전체 표 (약 30분 단위)

`→` 선행. 모듈: E=AIEye, R=AIRuntime, M=AIModels, A=App, T=tools, D=docs. "v1" = v1 문서의 ID(없으면 새 일).
TODO 보드에 올릴 때는 "할 일"을 제목, "완료 기준"을 Done when, 6절 해당 줄을 detail로 쓴다.

| ID | 할 일 | 모듈 | 선행 | 완료 기준 | v1 |
|---|---|---|---|---|---|
| P1 | EyeRun.loop 분할 ① 보기 조각 → EyeLoop.swift | E | — | 테스트 전후 같음, EyeRun 줄 수 감소 | P1 |
| P2 | 결정 처리·실행 확인 → EyeAct.swift | E | P1 | 위 | P2 |
| P3 | 대기·입력 감시 → EyeSettle.swift, sizes --lower | E | P2 | EyeRun ≤ 700줄, 상한 변경 없음 | P3 |
| P4 | EYE.md·주석·test_map 정리 | D | — | EYE.md가 지금 흐름, check_modules 통과 | P4 |
| M1 | EyeTrace 기록(옵트인·0600·7일·민감 앱 제외, defaults 키) | E | P3 | 켜면 걸음 기록, 끄면 없음, 7일 삭제 테스트 | T0.1 |
| M2 | EyeTiming 8구간 + 빠른 길 구간 + ModelHub 시각 계측(반환 동작 그대로) | E·R | P3 | eye.jsonl에 구간 필드, golden 같음 | T0.2 |
| M3 | eye-replay ①: mode2 replay(합성 기록 + fake CLI), 첫 행동 채점 | T | M1 | 자동 테스트에서 점수·시간, 실계정 없음 | T0.3 |
| M4 | eye-replay ②: 실제 기록 모드(별도 명령, 임시 홈, 고른 기록만), 변형 비교 | T | M3 | 두 변형 비교표, 명령이 따로 | T0.4 |
| M5 | 연습 페이지 8개 이상 + 끝 상태 판정 | T | — | 페이지마다 성공/실패를 내는 판정 | 새 |
| M6 | 40과제 ① 브라우저·Finder·설정 25개 + 판정 | T | M5 | 25과제 정의와 판정 스크립트 | T0.5 |
| M7 | 40과제 ② 메일·캘린더·메모 8 + 한국어 음성 7 | T | M6 | 나머지 15과제 | T0.6 |
| M8 | 40과제 실행기(임시 홈, `say` 음성 입력, 별도 명령) | T | M6, M7 | 한 명령으로 전부, 결과 JSON | T0.7 |
| M9 | 일상 40문장(한/영, 기대 갈래 표시, Kamil 11개 한국어판) | T | — | testEyeIntent에 표 | T0.10 |
| M10 | 기준선 + 실패 분류 보고서(지금 동작으로) | D | M2, M8, M9 | `docs/eye-baseline.md` | T0.8 |
| M11 | josh 대조(구독 모드, Jev 없음) | D | M6 | 대조표 | T0.9 |
| M12 | Kamil 대조(일상 문장·연습 페이지) | D | M5, M9 | 대조표 | 새 |
| H1 | 한 가지만 누르기: AXPress 또는 웹 행 마우스, 다시 누르지 않음 | E | — | testMacHands 웹 행 케이스 | 새 |
| H2 | 입력 확인(AXSelectedText → AXValue → 키 20자) | E | — | testMacHands 가짜 필드 | T5.4 일부 |
| H3 | 글자별 실제 키 + 120자 붙여넣기·클립보드 복원 | E | H2 | testMacHands | T5.4 |
| H4 | 덮인 창 거부(맨 앞 창 = AX hit) | E | — | testMacHands | 새 |
| H5 | 메뉴 막대 읽기(깊이 3, 예산, 단축키·✓) | E | — | testMacElements | T3.3 |
| H6 | menu 실행(닫힌 메뉴 AXPress, 위험 메뉴 카드) | E | H5 | 위험 규칙 테스트 | T3.4 |
| H7 | 스위치 상태 먼저 읽기 | E | — | testMacElements | T3.11 |
| H8 | place_window | E | — | testMacHands | T3.6 |
| H9 | open 탭 재사용·지어낸 경로는 첫 페이지 | E | — | 같은 사이트 탭으로 이동 | T3.5 |
| H10 | ⌘/⇧ 클릭·hover·세 번 클릭 | E | — | testMacHands | T3.2 일부 |
| H11 | 알림 기반 대기(80/600/1500 ms) + 화면 변화 | E | P3 | 대기 구간 p50 감소 | T1a.1 일부 |
| H12 | 클릭 뒤 반응(0.6초)·포커스 확인, 없으면 남은 줄 취소 | E | P2, H11 | testEyeCloudCLI(클릭 실패 → 입력 취소 포함) | T5.1 |
| H13 | 마우스 소유(첫 행동 때 가져옴, 6 pt) | E | P3 | testEye | 새 |
| H14 | 위험 보강 ①: 대화상자 글·Return | E | — | 위험 규칙 테스트 | 새 |
| H15 | 위험 보강 ②: 요청에 없는 키·셸 금지 목록 | E | — | 순수 테스트 | 새 |
| V1 | 웹·Electron AX 켜기/되돌리기 + 10페이지 측정 | E | — | 번호표 수·포함률 전후 | T4.2 |
| V2 | AX 목록 캐시(알림 무효화, 2초/10초) | E | — | testMacElements, marks 구간 감소 | T1a.2 일부 |
| V3 | marks 병렬 | E | P1, V2 | marks 구간 감소, testEye | T1a.2 일부 |
| V4 | 번호표 우선순위 + 다음 묶음 | E | V1 | 재생 포함률 | T4.3 |
| V5 | 작업 창 crop(1.25배) | E | P1 | 좌표 변환 테스트 | T4.1 |
| V6 | OCR 글자 클릭 | E | — | testMacElements | 새 |
| V7 | 깨끗한 캡처 테스트 | T | — | testEye | T4.4 |
| V8 | 음성 힌트 다듬기 | E | — | 순수 테스트 | 새 |
| F1 | EyeKeymap + eye_keymap.json, 없는 명령 거절 | E | M9 | testEyeIntent | T6.1 |
| F2 | 앱 사전(별칭·암시 앱) | E | — | testEyeIntent | 새 |
| F3 | 스위치·정정·즉답·이어 말하기 규칙 | E | F1 | testEyeIntent | T6.2 |
| F4 | 복합 요청·하나뿐인 라벨·검색칸 규칙 | E | F1 | testEyeIntent | 새 |
| F5 | EyeRouter(순수) + loop 연결 | E | F1, P2 | 순수 테스트, 갈래가 기록에 | 새 |
| F6 | ScreenModelSession.score/yesNo + AIModels 값 | R·M | — | 계약 테스트, MODULES.md 이유, snapshot | T6.3 |
| F7 | mlx_eye 후보 점수 + 앞부분 재사용 | T(res) | F6 | Python 테스트 | T6.4 |
| F8 | 로컬 객관식 + 갈래 8종 + 섞어 재확인 + 위험 이름 확인 | E | F7, F5 | 20문제 재채점, 일상 40 | T6.5 |
| F9 | 로컬 모델 비교(앱 밖) | T | F7 | 비교표 | T6.6 |
| F10 | 말하는 중 미리 판단 | E | F5, B3 | 말 끝 → 첫 행동 p50 | 새 |
| F11 | 로컬 yes/no → EyeExpect | E | F6, B17 | fake 테스트 | T6.7 |
| B1 | result 즉시 반환(ephemeral 1회 호출만) | R | M10 | golden 같음, 꼬리 제거 측정 | T1b.1 |
| B2 | ScreenCloudCall 프로토콜 + sendCloud 연결 | R·E | B1 | G8, MODULES.md, snapshot, testEye | T1b.2 |
| B3 | spare(패널·말 시작·호출마다), 격리·usage 확인 | R | B2 | 시작 overhead 감소, 격리 테스트 | T1b.3 |
| B4 | thinking/effort A/B | R | M4 | 정확도·시간 표 | T1b.4 |
| B5 | Codex app-server 줄 단위 검토 | R | B2 | 가능/불가 결론 | T1b.5 |
| B6 | EyeMemory 작업 기록 + told 교체 | E | P3 | 순수 테스트 | T2.1 |
| B7 | 그림 1~3장, 한꺼번에 버림 | E | B6, B2 | 그림 ≤ 3 | T2.2 |
| B8 | 문맥 A/B 4종, 결정 | T | M4, B7 | 결정과 숫자 | T2.3 |
| B9 | remember 메모 | E | B6 | 다음 걸음 문맥에 들어감 | T2.4 |
| B10 | 앱 노트 저장 + 실패 뒤 노트 정리 | E | B9 | 앱당 20줄, 민감 앱 제외·계정 격리 테스트 | T2.5 |
| B11 | 앱 노트 보기/지우기 화면 | A | B10, UI 채팅 끝 | 화면에서 보기·지우기 | T2.6 |
| B12 | EyePlan 체크리스트 | E | B6 | 순수 테스트 | T2.7 |
| B13 | 8회 한도 → 무진전 3걸음/180초/행동 40 | E | B6 | 한도로 끊기는 과제 0 | T1a.3 |
| B14 | 답당 12행동 + 끊기 + 중단 | E | P3 | testEyeCloudCLI | T1a.4 |
| B15 | 좌표 A/B, 결정 | T | M4 | 결정과 숫자 | T3.1 |
| B16 | 동사 정리(computer-use 이름 + menu·open·place_window) | E | B15, H6, H8 | EyeAnswerMap 테스트 | T3.2 |
| B17 | EyeExpect 판정기(AX·OCR, 오래 기다릴 땐 새 글자로 깨움) | E | B16 | 순수/fake 테스트 | T3.8 |
| B18 | done shows로 재질문 대체 + 무변화 완료 거부 | E | B17 | 재질문 호출 0 | T3.9 |
| B19 | hand_over shows | E | B17 | 조건 보이면 재개 | T3.10 |
| B20 | look/zoom region | E | B16 | 원본 해상도 crop 전송 | T3.7 |
| B21 | 채팅 mac_*에 menu·place_window | A | H6, H8, 사용자 결정 | ToolHub 도구, 같은 안전 규칙 | T3.12 |
| B22 | Codex 경로 동사 맞추기 | E | B16 | 같은 프롬프트로 Codex 답 파싱 | T3.13 |
| B23 | CLI 밖 시간 줄이기 | E | M10 | 해당 구간 p50 감소 | T1a.1 |
| G1 | deadEnd + 네 번째 클릭 | E | H12 | 순수 테스트 | T5.2 |
| G2 | goingRound + lookFirst | E | G1 | 순수 테스트 | T5.3 |
| G3 | 헛답 4번 종료 + 빈 답 2번 재요청 | E | B6 | 순수 테스트 | T5.7 일부 |
| G4 | 출력 복구 + 사이트 오류 반복 멈춤 | E | — | 순수, testEyeRecovery | T5.7 |
| G5 | 반복 차단(같은 단계 + 무변화) | E | B6 | 순수 테스트 | 새 |
| G6 | coversAll | E | B12, B18 | 순수 테스트 | T5.6 |
| G7 | 말로 끼어들기 | E | P3 | testEye | T5.5 |
| S1 | 스피커 echo 판정 | E | — | 순수 테스트 | 새 |
| S2 | 바깥 에이전트 연결 계획서(MCP) | D | MS3, 사용자 결정 | 계획서 | 새 |
| Q1 | replay를 test_map에(hook은 승인 후) | T | M4 | `--affected`가 replay 선택 | T7.1 |

83개: v1 62개를 모두 옮겼고(T1a.1·T1a.2·T3.2·T5.4·T5.7은 둘로 나눔) 새 일이 16개. 마일스톤 판정은 5절.

---

## 8. 사용자가 정할 것

| # | 언제 | 결정 | 추천 |
|---|---|---|---|
| 1 | 지금 | TODO 보드에 올릴지 | 0.4절 첫 묶음(P1~P4, H1·H2·H4·H5·H7, V1·V2·V6, F2·F6, M5·M6·M9)부터 |
| 2 | P | 파일 상한을 올릴지, 나눌지 | 나누기(상한 유지) |
| 3 | B2 | ModelHub에 새 공개 API(ScreenCloudCall) | 추가, MODULES.md에 이유 |
| 4 | B8 결과 | josh식 짧은 세션(d)을 쓸지 | A/B에서 확실히 이길 때만 |
| 5 | B21 | 채팅 AI에도 menu·place_window | 준다(같은 안전 규칙) |
| 6 | F9 결과 | LiteRT 엔진을 앱에 넣을지 | 측정 뒤 결정. MLX 객관식이 90%를 넘으면 안 넣음 |
| 7 | S2 | 우리 `mac_*`를 바깥 터미널 CLI에 열지 | MS3 뒤 별도 계획서로. 그 전엔 안 함(바깥 프로세스가 화면을 조작하는 새 경로라 위험이 큼) |
| 8 | Q1 | replay를 커밋 hook에(guard 변경) | 기준선이 안정된 뒤 |
| 9 | 언제든 | MIT 코드 조각을 가져올지 | 가져오지 않음. 방식·상수·단어 목록만, 출처 주석. 꼭 필요하면 `THIRD_PARTY_NOTICES.md`에 고지하고 따로 묻기 |

---

## 9. 위험과 확인할 것

- **EyeRun 분할 회귀:** 옮기기만 한다. testEye·testEyeCloudCLI·testEyeRecovery·실기 E2E로 전후 비교.
- **MacControl 공용 변경:** 채팅 `mac_*`가 같이 바뀐다. 새 동작은 기본 꺼짐, Eye에서 먼저 켠다. `mac_run` 20단계 안의 단계 검사도 같이 확인.
- **두 번 눌림:** Kamil이 겪은 실패. H1·H12는 "다시 누르지 않음"을 테스트로 고정한다.
- **AX 플래그 부작용:** `AXEnhancedUserInterface`는 일부 앱에서 창 애니메이션·성능에 영향이 있다고 알려져 있다(확인 필요). 앱이 끝날 때 되돌리고, 켠 앱 목록을 기록한다.
- **spare와 계정 격리:** 계정별 설정 폴더(ToolHome), 사용량 집계(usage kind `eye`), Enterprise 잠금이 spare에서도 맞는지.
- **Eye 호출이 기록에 남는 문제:** 세션 방식(d)은 `keepsRecord`·ephemeral 규칙과 부딪힐 수 있다.
- **Claude CLI 변화:** stream-json·플래그 동작은 업데이트로 바뀔 수 있다. B1은 golden 테스트로 고정.
- **구독 쿼터:** 기록이 길어지면 토큰이 는다. 반대로 빠른 길·12행동·`done shows`로 호출 수는 준다. 기준선과 비교.
- **미리 판단의 위험:** F10은 위험 요청을 미리 실행하지 않고, 최종 받아쓰기가 다르면 버린다.
- **개인 정보:** EyeTrace·앱 노트·메모는 이 Mac 안, 민감 앱 제외, 기본 꺼짐. 40과제는 테스트 계정·데이터만. 비밀번호 칸에 쓴 글은 어디에도 안 남김.
- **UI 채팅 충돌:** `EyePanel`·`EyeOverlay`·`EyeModelMenu`·App 설정은 그 채팅이 끝난 뒤.
- **목표 숫자:** josh 77%·Kamil 51/52·10/11은 개발자 측정이고 과제·채점이 다르다(Kamil은 가짜 앱·합성 음성). M11·M12 직접 대조가 최종 기준.
- **모르는 것:** CLI 밖 3.7초의 구성, Chrome에서 번호표의 웹 요소 포착률, 0~1000 좌표 vs 픽셀, 일반 MLX 모델이 객관식으로 몇 %까지 오르는지(Kamil 모델은 자기 프롬프트로 개조됨).

---

## 10. 부록

### 10.1 이미 잰 숫자 (우리)

| 항목 | 값 | 출처 |
|---|---|---|
| Eye 클라우드 걸음 p50 (Haiku, 실사용) | 7.2초 | 실사용 테스트 기록 회차 3 |
| Claude CLI cold: 첫 token / result / 종료 (p50) | 2.23 / 2.59 / 3.40초 | `docs/eye-cli-resident.md` |
| CLI 시작 비용 / 종료 꼬리 | 0.59 / 0.83초 | 위 |
| 상주(resident) result | 1.03초, 하지만 답 반복 10/10 | 위 |
| spare result | 1.97초(cold 2.38초) | 위 |
| 정지 화면 20문제, Sonnet 한 걸음 | 2.9초 | 모델 비교 벤치 |
| 로컬 Qwen 2B 정지 화면 | 4/20 | 위 |

### 10.2 브라우저 다단계 6과제 (2026-12-24, `43c7612`, 클라우드 각 3회)

| 모델 | 목표 달성 | 달성 후 응답 | 전체 중앙값 / p90 (초) | 호출 합계 |
|---|---:|---:|---:|---:|
| Sonnet 5.5 | 15/18 | 13/18 | 15.5 / 49.2 | 74 |
| GPT-6.1-Terra | 15/18 | 15/18 | 19.3 / 46.1 | 71 |
| Haiku 5.5 | 10/18 | 9/18 | 18.4 / 53.0 | 81 |
| GPT-6-Luna | 10/17 | 10/17 | 15.0 / 39.3 | 47 |
| Qwen3.5 9B | 0/9 | 0/9 | 178.3 / 370.0 | 79 |

- 과제: 도시·날짜·최저가(Google Flights) / 날짜 선택·검색 / Ginzton 검색 / GitHub HTTPS 주소 / Wikipedia Stanford Land 섹션 / 팝업 닫고 폼 입력. 원래 Mac 채팅 폴더 `eye-bench/`에만 있고 저장소엔 없다.
- 최저가 과제는 다섯 모델 모두 실패. Sonnet 2회차는 가격이 보이는 상태에서 8회 한도에 걸렸다(→ B13).
- 날짜 검색 뒤 사이트 오류에서 Sonnet은 Reload를 반복하다 중단, Terra는 3회 모두 오류를 설명(→ G4).
- 중복 제안·행동: Haiku 6, Sonnet 4, 로컬 9B 14(→ B6, G1, G5).
- 조건: headless Chrome 1512×900, 마크 60·low effort·8회 호출·답당 4행동. 앱의 AX·카드·완료 재확인은 포함 안 됨.

### 10.3 비교 대상이 발표한 숫자 (모두 개발자 측정)

| | 값 | 출처 |
|---|---|---|
| josh 실제 과제 48개 | Haiku 5.5 37/48, Sonnet 5.5 35/48 | josh `README.md:126-129` |
| josh 첫 행동 | 약 1초(스크린샷 → 첫 행동), thinking 끔 0.97초 vs 켬 2.28초(API 경로, 10요청 × 2) | `README.md`, `PilotClaude.swift:182-184` |
| josh 자기 통과 기준 | 95% 이상, 부탁 안 한 보내기 0, 쉬운 과제 2초 안 | `Test/PilotTrial.swift:344-369` |
| Kamil 일상 11개 | 10개 규칙으로 즉시(0.5~50 ms), 1개 측정 불가 | `bench/results/RESULTS.md:36-50` |
| Kamil 가짜 앱 52과제 | 51/52(모델 1.0, 2026-12-22) | `bench/results/tasks.json` |
| Kamil 결정 시간 | AX 목록에서 고르기 0.29초, 그림 위치 찾기 1.1초, 글 답 2.0초(M4 Pro) | Kamil `README.md` |
| Kamil 말 끝 → 미리보기 | 2,393 → 336.5 ms(미리 판단 전/후) | Kamil `README.md` |

### 10.4 비교 대상 코드 위치

josh (`67a158f`, 경로는 `Skyfall/Pilot/` 기준):

| 무엇 | 위치 |
|---|---|
| 작업당 프로세스, 플래그 | `PilotClaudeCode.swift:496-511` |
| `CALL` 줄 파서, `lastInAReply`, `mostCalls`, interrupt | `PilotClaudeCode.swift:274-386`, `:628-684` |
| 예비 프로세스, 띄우는 시점 | `PilotClaudeCode.swift:742-773`, `PilotController.swift:641`, `:1520` |
| 세션 교체와 이유(1 MB당 2.1초) | `PilotClaudeCode.swift:112-139` |
| 그림 1~3장, 5만 자 줄이기 | `PilotClaude.swift:443-491` |
| 구독 모드에서 빠지는 도구 | `PilotClaude.swift:424`, `:438` |
| remember, 앱 노트, 노트 정리 | `PilotClaude.swift:64-92`, `PilotAppNotes.swift:14-43`, `PilotClaude.swift:663-692` |
| 클릭 반응 확인 | `PilotClaude.swift:1158-1173` |
| deadEnd · goingRound · lookFirst · 네 번째 클릭 · 헛답 · 빈 답 | `PilotClaude.swift:519-556`, `:1133-1155`, `:1362-1385` |
| `<invoke>`·글로 쓴 단계 | `PilotClaude.swift:622-656`, `:1315-1328` |
| 끼어들기 | `PilotSteering.swift`, `PilotClaude.swift:880-886` |
| 대기, 오래 기다릴 때 새 글자 | `PilotController.swift:2040-2120`, `:2615-2672`, `PilotJev.swift:651-702` |
| 창 crop | `PilotController.swift:2599-2613` |
| 메뉴 목록 | `PilotMac.swift:40-80`, `:440-458` |
| 글자별 키·붙여넣기 | `PilotInput.swift:310-375` |
| 마우스 소유 | `PilotController.swift:1369-1428`, `PilotMonitors.swift:11-53` |
| 안전 | `PilotExecutor.swift:287-350`, `PilotBlindKeys.swift:26-40` |
| 시험 | `PilotReplay.swift`, `Test/PilotTrials.swift`, `PilotRealTrials.swift`, `PilotTest/pages` |

Kamil (`04da3e6`, 경로는 `swift/Sources/` 기준):

| 무엇 | 위치 |
|---|---|
| 규칙 순서 | `SkyfallCore/Cascade.swift:1477-1619` |
| 문법 · 정정 · 앱 사전 · 암시 앱 | `Grammar.swift`, `Corrections.swift`, `AppIndex.swift`, `AppWords.swift` |
| 단축키 표 | `/keymap.json` |
| 닫힌 메뉴 · 스위치 | `ClosedMenus.swift:18-200`, `Switches.swift`, `Cascade.swift:1652-1675` |
| 객관식 · 앞부분 재사용 · 갈래 | `Model.swift:202-253`, `:791-845`, `Router.swift` |
| 섞어 재확인 · 위험 이름 | `Safety.swift:41-111` |
| 후보 순위 · 다음 묶음 | `ScreenCandidates.swift:13-150` |
| 웹 AX 켜기 · 목록 캐시 | `WebAccessibility.swift:21-122`, `TreeFreshness.swift` |
| OCR 글자 클릭 | `ScreenText.swift:61-155` |
| 음성 힌트 | `ScreenVocabulary.swift`, `AppleSpeechEngine.swift:261-288` |
| 누르기 · 입력 확인 · 덮인 창 | `SkyfallSession/AXActions.swift:42-353` |
| 웹 행 마우스 · 대기 · 재확인 · 완료 거부 · 반복 차단 · 미리 판단 | `SkyfallSession/RealSession.swift:3936-3942`, `:513-530`, `:3710-3874`, `:4505-4547`, `:1461-1527` |
| 안전 단어 · 키 · 셸 · 비밀번호 | `RiskyControls.swift`, `Safety.swift:156-274`, `Cascade.swift:874-905`, `ShellAccess.swift:44-90`, `Privacy.swift:97-101` |
| echo 판정 | `ReplyEcho.swift` |
| 바깥 에이전트(MCP) | `AgentRelay.swift`, `AgentLink.swift`, `SkyfallApp/AgentConnect.swift` |
| 빼 버린 보조 클릭 | 커밋 `67b7051`, `c256b13`, `b7ed6f8` → `fc7ce1a` |

### 10.5 이전 문서

- v1: 이 파일의 `846be79` 버전(62 TODO). 원래 Mac 채팅 폴더의 `Eye-vs-Skyfall-격차-분석.md`, `Eye-Skyfall-따라잡기-계획.md`(v1·v2)를 합친 것이었다.
- `docs/MAC_CONTROL_PLAN.md`(2026-12-17): 채팅 AI `mac_*` 1단계. 그 2단계 후보(로컬 음성, AXObserver)는 이 계획의 V8·H11로 옮겼다.
