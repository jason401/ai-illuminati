# Mac 조작 빠르게 하기 (Skydive식) — 계획

목표: 같은 구독 CLI로 Mac 화면 조작을 **덜 묻고, 덜 틀리고, 쿼터를 덜 쓰고, 더 안전하게** 한다.
조건: 유료 API 없음, 외부 코드·모델 없이 Apple 내장 기능(AX, Vision, ScreenCaptureKit, CGEvent)으로 직접 만든다.

## 왜 지금 느린가
- 동작 하나마다 `mac_screenshot` → 모델 생각 → `mac_click` → 다시 스크린샷. 모델 호출이 동작 수만큼 든다.
- 그림 한 장 ≈ 1,500 token(1360px 기준, 추정). 10장이면 약 15k가 context에 쌓인다.
- 좌표를 그림에서 짐작하니 긴 작업일수록 한 번은 엉뚱한 데를 누른다.
- 앱을 한 번 허락하면 그 답 안에서는 보내기·삭제도 다른 버튼처럼 눌린다.

## 1단계 (이번 업데이트)
| # | 무엇 | 도구 | 효과 |
|---|---|---|---|
| 1 | 앞 창의 버튼·입력칸·글자를 번호 붙은 글 목록으로 | `mac_ui` | 그림 대신 글. 두 번째부터는 바뀐 것만(+ 추가, - 사라짐, ~ 값 바뀜) |
| 2 | 번호로 누르기·입력하기 | `mac_click element`, `mac_type element` | 좌표 짐작 없음. 버튼은 AXPress(마우스 안 움직임), 안 되면 가운데 클릭 |
| 3 | 화면이 될 때까지 앱이 기다림 | `mac_wait` | "이 글자가 나타날(사라질) 때까지" 최대 30초. 확인용 모델 호출이 없어짐 |
| 4 | AX가 빈 앱의 글자 읽기 | `mac_screenshot ocr` | Vision OCR로 글자와 위치만 돌려줌(그림 없음) |
| 5 | 여러 동작을 한 번에 | `mac_run` | 클릭·입력·키·열기·스크롤·기다리기 최대 20단계. 끝나면 바뀐 것만 돌려줌 |
| 6 | 되돌릴 수 없는 동작 카드 ④ | (자동) | 보내기·삭제·결제·제출·송금 같은 버튼, cmd+return·cmd+delete 같은 키는 앱을 허락했어도 매번 묻는다 |

번호 규칙: 같은 답 안에서 같은 요소(역할+이름+같은 이름 중 몇 번째)는 같은 번호를 유지한다. 그래서 diff에 안 나온
요소도 앞에서 본 번호로 계속 쓸 수 있다. 화면에서 사라진 번호를 쓰면 "mac_ui로 다시 보세요"라고 돌려준다.

### 허가는 그대로
- macOS 권한(화면 기록·손쉬운 사용), 모든 AI 공통 스위치(화면 보기·클릭/입력·앱 열기; 2027-01-01부터 AI별이 아님), 앱 카드 ③(답마다 앱마다 1번,
  설정·키체인·터미널·IDE는 늘), 비밀번호 칸·AI Illuminati 자기 창 차단, Esc·사용자 입력 시 멈춤은 그대로다.
- `mac_ui`·`mac_wait`·OCR은 "화면 보기 켬"일 때만, `mac_run`은 "클릭/입력"이 끔이 아닐 때만 나온다. `mac_run` 안의
  각 단계도 따로 검사하고 카드도 단계마다 그대로 뜬다.
- 카드 ③과 ④가 한 동작에 겹치면 카드 하나로 묻는다.
- 비밀번호 칸 값은 목록에 안 나온다. 입력한 글자는 카드·기록에 남기지 않는다(지금과 같음).

### 한계 (알고 가는 것)
- ④는 버튼 이름과 단축키로만 알아본다. 메신저에서 그냥 Return으로 보내는 경우는 못 막는다.
- Electron(Slack·Notion 데스크톱), Java GUI(MATLAB·COMSOL)는 AX가 적어서 OCR·스크린샷으로 돌아간다.
- 판단력은 같은 구독 모델이다. 바뀌는 건 눈(글 목록·diff), 손(번호·묶음), 호출 횟수다.

## 측정 (①)
- `mac_ui`는 읽는 데 걸린 시간을, `mac_run`은 단계마다 걸린 시간을 결과에 적는다. 실제 사용에서 이 숫자와 답 전체
  시간으로 "모델 호출 10번 → 2번"이 몇 초 차이인지 잰다. 아직 실측 전이다.

## 2단계 이후 (1단계 결과를 보고 정함)
- grounder 비교: AX가 빈 앱이 얼마나 많은지 본 뒤, 로컬 GUI 모델(Qwen-VL·UI-TARS·OmniParser 계열)을 라이선스·정확도·
  속도로 비교한다. 직접 학습은 데이터·GPU 때문에 하지 않는다.
- 로컬 음성 받아쓰기(온디바이스 Speech).
- 화면 변화 알림(AXObserver)으로 `mac_wait`의 0.3초 polling 대체.

## 코드 위치
- `app/modules/AIIntegrations/MacControl.swift`: 도구 목록, 손(클릭·입력·키·열기), 카드, 잠금, 띠.
- `app/modules/AIIntegrations/MacElements.swift`: AX 목록·번호·diff, 기다리기, OCR, ④ 판정, `mac_run`.
- `app/macos/ToolHub.swift`: 도구별 대기 시간(`MacControl.callWait`), 느린 도구 목록(`MacControl.slowNames`).
- `app/resources/workspace_mcp.py`: `mac_run`은 카드가 여러 번 뜰 수 있어 bridge가 오래 기다린다.
- 테스트: `tools/tests/mac_elements.swift` (`testMacElements`), `tools/tests/mac_hands.swift`.
