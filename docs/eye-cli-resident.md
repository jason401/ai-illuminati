# Eye 클라우드 단계: Claude CLI 상주 실측 (Eye TODO 11, 2026-12-23)

질문: Eye 클라우드 단계 중앙값 7.2 s(Haiku, 이미지 포함, `Eye-실사용-테스트-기록-분석.md` 회차 3). 지금은 단계마다
`claude`를 새로 띄운다(`EyeCloud.decide` → `Answerer.ask/stream`). 한 프로세스를 상주시키면(`--input-format stream-json`)
실제로 몇 s 줄어드나? 앱 코드는 바꾸지 않았다.

**결론: 상주화(한 프로세스에 여러 단계)는 하지 않는다.** 상주가 없애는 CLI 몫은 시작 비용 약 0.5~0.6 s이고, 이것은 상태 없는
1회용 프로세스를 미리 띄워 두는 것(spare)으로 똑같이 없어진다. 따로, 앱이 `result` 뒤 프로세스 종료까지 기다리는 약 0.8 s는
상주 여부와 무관하게 줄일 수 있다. 둘 다 별도 TODO로 남긴다(아래 "후속").

## 측정 방법
- 스크립트: `tools/bench/eye_cli_resident.py`, 원자료: `tools/bench/results/eye-cli-resident-{run1,run2,idle60}.json`
  (시간·토큰 수·답의 첫 verb·길이·짧은 해시만; 답 원문·이메일·토큰·원시 이벤트는 남기지 않음).
- 개인 Claude 계정(이름이 학교/회사 계정이면 스크립트가 거부), Claude Code 2.1.300, `--model haiku --effort low`(CloudPick과 같음).
- 플래그는 Answerer의 Eye 호출과 같음: `-p --tools "" --no-session-persistence --safe-mode --strict-mcp-config --mcp-config
  {"mcpServers":{}} --no-chrome --input-format stream-json --output-format stream-json --verbose --include-partial-messages`.
  cold는 Answerer처럼 메시지를 0600 파일로 써서 stdin에 붙인다(메시지는 시간 재기 전에 만듦). 상주·spare는 열린 pipe가 필요해서 pipe.
  환경: 이 셸의 `CLAUDE*`/`ANTHROPIC*` 변수를 빼고 `CLAUDE_CONFIG_DIR`=계정 폴더, `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1`.
  작업 폴더는 `mktemp`. 앱의 AutoGuard PATH shim·화면 캡처·shrink는 거치지 않았다(CLI 몫만).
- 입력: 개인 정보 없는 가짜 브라우저 화면 PNG 1280×831(1512×982 화면을 EyeCloud가 줄이는 크기), `EyeCloud.prompt` 그대로 +
  `EyeMarks.promptLines` 형식 marks 60개(EyeCloud.marks) + 목표. 텍스트 약 5.6 k자, 요청 하나 ≈ 6.6 k input tokens.
- 그림과 note 첫 줄은 호출마다(방식·단계·실행마다) 몇 픽셀/한 줄 다르게: 실제 Eye처럼 다른 호출의 그림이 prompt cache에 맞지 않게.
  (첫 시도에서 방식끼리 같은 메시지를 써 뒤 방식이 앞 방식의 캐시를 읽는 것을 보고 고침.)
- 한 단계 안에서 방식을 번갈아 돌림(네트워크 변동이 고르게 들어가게).
  - **cold**: 지금 방식. 단계마다 새 프로세스.
  - **resident**: 프로세스 1개 상주, 단계마다 user 메시지 1개 추가(대화가 쌓임).
  - **cleared**: 프로세스 1개 상주, 단계 전에 `/clear` 메시지 → 매 단계가 자기 화면만 봄(cold와 같은 문맥).
  - **spare**: cold처럼 1회용이지만 단계 약 3.3 s 전에(앞 방식이 도는 동안) 띄워 둠. 단계는 메시지만 쓰고 stdin 닫음.
- 시간은 메시지를 보낸 시점(cold는 프로세스 실행 직전)부터: 첫 text token, `result` 이벤트, 프로세스 종료(cold·spare).
  `API` = 그 턴의 `duration_api_ms`, overhead = result − API(출력 길이와 무관한 CLI 몫), tail = 종료 − result.
- "오류 0"은 CLI의 `is_error` 기준이다. 답의 정확도는 채점하지 않았다.

## 결과 (p50 / p90, s; n=10, idle은 n=4)
실행 1 (16:24, cold·resident·cleared):

| 방식 | 첫 token | result | 종료 | API | overhead | tail | cache_read | cache_write | output tok |
|---|---|---|---|---|---|---|---|---|---|
| cold | 2.23 / 2.43 | 2.59 / 2.74 | 3.40 / 3.56 | 1.95 / 2.26 | 0.59 / 0.66 | 0.83 / 0.91 | 2348 | 4278 | 268 |
| resident | 0.81 / 1.04 | 1.03 / 1.27 | — | 1.01 / 1.25 | 0.01 / 0.02 | — | 2348 → 37.6 k | 3859 | 93 |
| cleared | 1.81 / 2.08 | 2.10 / 2.49 | — | 2.08 / 2.47 | 0.01 / 0.02 | — | 2348 | 4401 | 317 |

실행 2 (16:25, cold·spare·cleared):

| 방식 | 첫 token | result | 종료 | API | overhead | tail | cache_read | cache_write | output tok |
|---|---|---|---|---|---|---|---|---|---|
| cold | 2.07 / 2.25 | 2.38 / 2.67 | 3.19 / 3.46 | 1.90 / 1.99 | 0.51 / 0.63 | 0.81 / 0.85 | 2348 | 4278 | 274 |
| spare | 1.62 / 1.79 | 1.97 / 2.17 | 2.59 / 2.79 | 1.94 / 2.13 | 0.03 / 0.04 | 0.77 / 0.79 | 2348 | 4278 | 258 |
| cleared | 1.46 / 1.98 | 1.76 / 2.31 | — | 1.75 / 2.30 | 0.01 / 0.02 | — | 2348 | 4401 | 283 |

spare를 60 s 놀린 뒤 사용 (16:30): spare 첫 token 1.55, result 1.83, 종료 2.49, overhead 0.03, tail 0.65, idle RSS 205 MB /
같은 시간 cold 첫 token 2.11, result 2.42, 종료 3.29, overhead 0.57. 60 s 놀아도 spare 이득은 그대로.

`/clear` 자체 0.01 / 0.03 s. 모든 실행: CLI 오류 0, 계정 폴더 `projects/`에 새 세션 폴더 0, accounts.json 해시 변화 없음.
계정 폴더에서 바뀐 파일은 CLI 자신이 쓰는 `.claude.json`과 그 백업 회전(`backups/.claude.json.backup.*`)뿐 — 앱의 모든 Claude 호출이
똑같이 하는 일이다(막으려면 계정 폴더를 복사해야 하는데, 로그인이 폴더 경로별 Keychain 항목이라 복사본은 로그인되지 않는다).

### 읽는 법
- **CLI 시작 비용 ≈ 0.5~0.6 s** (cold overhead). spare·cleared·resident는 0.01~0.03 s. 첫 token 차이(0.45~0.6 s)도 같은 몫.
  spare와 cleared의 result 차이(실행 2: 1.97 vs 1.76 s)는 API 시간 차이(1.94 vs 1.75)이고 overhead는 같다 — 서버 쪽 변동.
- **종료 꼬리 ≈ 0.65~0.9 s**: `result` 뒤 프로세스가 끝날 때까지. 앱은 stdout EOF와 종료까지 기다린다(`Answerer.swift` 읽기 루프 뒤
  `while process.isRunning` / `waitUntilExit`). 지금 빌드는 완성된 줄을 종료 전에 실행하므로(`EyeCloud.LineFeed`) 첫 행동은 꼬리를
  기다리지 않는다. 다만 `EyeCloudCall.more`가 호출이 끝날 때까지 다음 단계를 막아서, 줄 실행이 꼬리보다 먼저 끝나면 그 차이만큼 다음
  단계가 늦는다 — 꼬리 0.8 s는 절약의 **상한**이다.
- **cache**: cold·spare·cleared 모두 매 단계 Claude Code system prompt 2348 tokens만 읽고 그 단계의 텍스트+그림 ≈ 4.3 k를 새로 쓴다.
  화면이 매번 바뀌므로 상주해도 캐시 적중은 늘지 않는다. resident만 이전 단계 전체를 읽어 단계마다 +3.9 k(10단계에 37.6 k).
- **resident(누적)**: 2~10단계 답이 1단계 답과 해시까지 같았다(10/10; cold는 10번 중 우연히 같은 답 한 쌍). 이 벤치는 화면이 몇 픽셀만
  다르므로 같은 답이 꼭 틀린 것은 아니다. 다만 이전 답을 그대로 반복하는 경향과 단계마다 커지는 입력은 실제로 확인됐다. 상주하려면
  단계마다 `/clear`가 필요하다고 보고 비교는 cleared로 했다.
- **output 230~320 tokens인데 보이는 답은 ~50~80 tokens**: 한 호출의 이벤트를 세어 보니 Haiku가 text 앞에 thinking 블록(내용 없이
  signature만)을 낸다. API 시간 ~2 s의 상당 부분이 이것으로 보인다(추정, 끄고 잰 적 없음).

## 7.2 s 중 어디까지가 CLI인가
`~/Library/Logs/AI Illuminati/eye.jsonl`의 cloud 행 12개(12-22 회차 3, 빌드 6ccc762). 그 빌드의 `EyeCloud.decide`는
`Answerer.ask`가 돌아온 뒤(= 프로세스 종료 뒤) `ms: Date() − started`로 파싱했다(`git show 6ccc762:app/modules/AIRuntime/CloudEye.swift`
142~158행). 그래서 그 행의 `decodeMS`는 호출 전체이고, 중앙값 **3.5 s**(2.6~5.5)로 벤치 cold "종료" 3.2~3.4 s와 맞는다.
`decisionMS` 중앙값 7.1 s, 나머지 **3.7 s**(0.2~6.2, 두 무리)는 CLI 밖이다(단계 기준점 `since`가 목표 시작·대기 시작일 때의 시간,
marks 수집 등; 이 로그로는 더 못 나눈다). 지금 빌드는 줄 단위 실행이라 이 행들과 직접 비교되지 않는다.
→ CLI 쪽에서 줄일 수 있는 것은 호출 약 3.3 s 중 최대 약 1.4 s(시작 0.55 + 꼬리 0.8 상한), 단계 7.2 s의 최대 약 20%.

## 결정: 상주화 하지 않음 — 이유
| p50, s | 상주(cleared) | spare (+ result에서 반환) | 지금(cold) |
|---|---|---|---|
| 첫 token (실행 2) | 1.46 | 1.62 | 2.07 |
| CLI overhead (세 실행) | 0.01 | 0.03 | 0.51~0.59 |
| 호출 끝 (실행 2) | 1.76 | 2.59 (result에서 반환 시 1.97) | 3.19 |

- **절약 s**: 상주가 없애는 것은 시작 비용 0.5~0.6 s(첫 행동과 호출 끝 모두)와, 프로세스가 안 끝나므로 종료 꼬리 ~0.8 s(상한).
  spare는 시작 비용을 똑같이 없애고(overhead 0.03 vs 0.01), 꼬리는 상주 없이도 `result`에서 반환하면 없어진다. 상주만의 추가 이득은
  측정 잡음 안이다. 캐시 적중도 늘지 않는다.
- **복잡도**: 상주는 (1) 단계마다 `/clear`를 stream-json 메시지로 보내는, 문서화되지 않은 slash command 동작에 기대고(CLI 업데이트에
  깨질 수 있음, `--disable-slash-commands`도 못 씀), (2) 턴 경계·`result` 짝 맞추기(늦게 온 이전 턴의 `result`를 다음 단계로 읽지 않게),
  (3) "멈춰"·새 요청 취소 때 interrupt 제어 요청이나 kill 후 재시작, (4) 계정 전환·모델/effort 변경·로그인 갱신 때 재시작,
  (5) 한 프로세스가 여러 단계·목표의 화면을 메모리에 계속 들고 있음(EyeCloud의 "Nothing is kept" 원칙 약화; 디스크엔 안 남음)이
  필요하다. spare는 지금과 같은 1회용·상태 없는 호출이라 Answerer 경로를 거의 그대로 쓰고 stdin만 미리 연다.
- **실패 시 복구**: spare가 죽었거나(EOF), 계정·모델·effort가 바뀌었거나, 오래 됐으면 버리고 지금처럼 cold — 최악이 지금과 같다.
  상주는 턴 도중 죽으면 반쯤 온 줄을 버리고 재시작·재전송해야 하고, `/clear`가 실패하면 문맥이 섞인 채 다음 단계가 돈다.
- **비용**: spare는 Eye가 켜져 있는 동안 idle 프로세스 1개(RSS 약 205 MB). 상주도 같은 크기.

## 후속 (별도 TODO 후보, 이 TODO에서 구현 안 함)
1. **Eye 호출은 `result` 이벤트에서 반환** (호출 끝 최대 −0.8 s): Answerer의 stream-json 경로에서 Eye(stateless) 호출에 한해 `result`를
   받으면 답을 돌려주고 프로세스는 뒤에서 끝나게(또는 짧은 유예 뒤 종료). 사용량 기록(TokenLedger)은 `result`의 usage로 가능.
   실제 이득은 EyeTiming에서 "마지막 줄 실행 끝 → 호출 끝" 대기를 재서 확인.
2. **spare 프로세스** (첫 행동·호출 끝 각 약 −0.5 s): Eye 목표가 시작될 때와 호출 하나를 쓸 때마다 같은 계정·플래그로 다음 `claude`를
   띄워 둔다. 쓸 때 계정·모델·effort가 다르거나 프로세스가 죽었으면 버리고 cold. Eye가 꺼지면 종료. 60 s idle까지 확인(그 이상 미측정).
3. (측정) **Haiku thinking 끄기**: Eye 한 줄 답에 thinking ~200 tokens. 끄는 방법과 정확도 영향을 따로 잰다.
4. (측정) 7.2 s 중 CLI 밖 3.7 s: EyeTiming에 호출 시작 시각을 따로 남겨 marks 수집·대기 몫을 나눈다.

## 한계
- 한 Mac(MacBook Pro M3 Pro), 한 시간대(16:24~16:31), 방식마다 n=10(idle n=4). 절대값은 네트워크·서버 부하에 따라 변한다.
  방식 간 차이(overhead 0.5~0.6 s, 꼬리 0.65~0.9 s)는 세 실행(과 고치기 전 예비 실행 세 번)에서 같았다.
- 가짜 화면이라 답이 대부분 `done`/`say` 한 줄. 실사용 답(클릭 여러 줄)은 API 시간이 다를 수 있으나 overhead·꼬리는 출력과 무관.
- 답의 정확도는 채점하지 않았다.

## 재현
```
python3 tools/bench/eye_cli_resident.py --account <개인 Claude 계정 id> -n 10 --modes cold,resident,cleared --out /tmp/run1.json
python3 tools/bench/eye_cli_resident.py --account <id> -n 10 --modes cold,spare,cleared --out /tmp/run2.json
python3 tools/bench/eye_cli_resident.py --account <id> -n 4 --modes spare,cold --idle 60 --out /tmp/idle60.json
```
계정 id는 accounts.json의 `id`(이메일 아님). accounts.json은 읽기만 하고 실행 전후 해시를 비교한다.

## Eye v3 B1·B3 구현 확인 (2026-12-26, 가짜 CLI)

`project_run test-only-eye-v3`의 `testClaudeCLI`에서 측정했다. 테스트 홈의 가짜 CLI가 시작 후 **350 ms** 기다렸다가
준비된 PID를 기록한다. stdin에서 user 한 줄(그림 3개)과 EOF를 받고 첫 text와 `result`를 연달아 출력한 뒤
**700 ms** 더 기다리고 stderr를 쓰고 끝난다. 아래는 각 호출 시작 기준 ms, 한 번씩 측정한 값이다.
spare는 입력을 보내기 전에 준비를 확인했다. `exit`는 AIRuntime이 프로세스 종료를 확인하고 보낸 이벤트다.

| 호출 | 첫 text | result | 반환 | exit | 반환 뒤 남은 시간 |
|---|---:|---:|---:|---:|---:|
| cold (첫 실행) | 3467 | 3467 | 3473 | 4179 | 706 |
| spare | 10 | 10 | 13 | 713 | 700 |
| spare (완성된 답만 받는 확인 호출) | 2 | 2 | 3 | 782 | 779 |
| 계정 폴더 변경 → cold | 413 | 413 | 416 | 1184 | 768 |
| 새 폴더의 spare | 2 | 2 | 2 | 787 | 785 |
| spare의 stdin이 닫혀 쓰기 실패 → cold | 1157 | 1157 | 1161 | 1947 | 786 |

- B1은 `result` 뒤 0~6 ms에 반환했다. 그 뒤 700~786 ms 동안 파이프를 끝까지 읽고 프로세스를 회수했다.
  같은 CLI의 일반 스트림은 종료까지 기다렸다. 사용량은 화면 요청마다 `eye` 한 건씩만 기록됐다.
- B3은 준비된 PID가 한 번만 쓰였고 첫 text까지 2~10 ms 걸렸다. 폴더가 바뀌면 예전 PID에는 그림이 가지 않았다.
  첫 cold는 설정한 대기보다 3초 이상 더 걸렸다. 이 값에는 테스트 실행 환경과 Python 기동 시간도 들어간다.
  이 실험은 시작 대기와 종료 대기가 호출에서 빠지는지 확인한다. 실제 Claude 속도는 위의 별도 실측을 참고한다.

병합 뒤 재검증에서 확인 호출의 `exit`가 5초 안에 오지 않은 적이 있었다. 실행 전에 등록한
`terminationHandler`와 파이프 입출력이 모두 끝나면 `exit`를 보내도록 바꿨다. 확인 호출은 이제 가짜 CLI가
`result` 직후 stdout·stderr를 먼저 닫고 700 ms 뒤에 종료한다. 재실행에서 `result`는 8 ms, 반환은 10 ms,
`exit`는 715 ms였고 이때 PID가 사라진 것도 확인했다. 같은 실행에서 첫 text는 cold 510 ms, spare 2 ms였다.

`cfbfa55`의 실행 코드와 테스트로 `test-only-claude-cli`를 돌리면 `screen refill reaped`에서 실패했다(exit 133).
이때 교체 프로세스는 시작됐고 두 자식 PID가 모두 사라진 뒤에도 `exit`가 오지 않았다. 그래서 화면 호출은
파이프를 다 읽은 뒤 별도 스레드에서 `waitUntilExit()`를 호출하지 않고 위의 종료 통지를 사용한다.
별개로 spare를 꺼낼 수 있게 하는 순간과 준비 중 표시를 지우는 순간을 같은 잠금 안에 넣었다.
테스트는 이제 이전 PID를 살려 둔 상태에서 다음 프로세스가 시작되는지 먼저 확인하고, 이어서 종료 통지와 PID 회수를 확인한다.
다른 시험은 준비 스레드를 spare를 내놓은 직후에 붙잡아 두고 그 spare로 send한다. 그 send가 다음 spare를 띄워야 통과한다.
예전 순서(내놓은 뒤에 준비 중 표시를 지움)로 되돌리면 이 시험이 실패하는 것도 확인했다.

## 실측 다시 (2026-12-26 02:46, Claude Code 2.1.300, 개인 계정, Haiku, n=8)

`python3 tools/bench/eye_cli_resident.py --account <개인 Claude> -n 8 --modes cold,spare` (위와 같은 화면·프롬프트·플래그).
오류 0, 계정 폴더에 새 세션 폴더 0, accounts.json 그대로.

| p50, s | 첫 token | result | 종료 | API | overhead (시작 비용) | tail (result → 종료) |
|---|---:|---:|---:|---:|---:|---:|
| cold | 1.73 | 2.03 | 2.52 | 1.75 | 0.25 | 0.49 |
| spare | 1.50 | 1.78 | 2.24 | 1.75 | 0.03 | 0.46 |

- 지금 CLI의 시작 비용은 0.25 s(12-22의 0.5~0.6 s보다 작다). spare(B3)가 그것을 0.03 s로 줄여 첫 token과 result가 각각
  약 0.23~0.25 s 빨라졌다.
- tail 0.46~0.49 s는 B1이 호출에서 뺀다(호출은 `result`에서 돌아오고 종료는 뒤에서 기다린다). 두 가지를 합친 호출 끝은
  cold 종료 2.52 s → spare result 1.78 s, 약 0.74 s 짧다(같은 실행의 p50끼리).
