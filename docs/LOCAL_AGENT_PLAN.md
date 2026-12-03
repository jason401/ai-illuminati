# 로컬 모델에 손 달기 (Illuminati loop) 계획

목표: 로컬 모델(Ollama·MLX·로컬 서버)이 남들(Hermes Agent + Qwen)처럼 파일을 읽고, 고치고, 테스트하는 일을
**반복**하게 만든다. Claude·Codex·Gemini 쪽 코드는 바꾸지 않는다.

결정 (2026-12-02, 사용자):
- Hermes·OpenCode를 앱에 붙이지 않는다. **Illuminati loop를 직접 만든다.** 둘 다 MIT라 방식과 문구를 참고한다.
- Hermes는 터미널에서 같은 TODO를 푸는 **비교 기준(답안지)** 으로만 쓴다.
- 수정은 항상 앱의 손(작업 폴더 권한, 고치기 전 백업, 검수)을 거친다.

참고 자료 요약: [LOCAL_AGENT_REFERENCE.md](LOCAL_AGENT_REFERENCE.md). 비교용 TODO와 채점기: `tools/local_agent_bench/`.

## 전체 순서

| 단계 | 이름 | 어디서 | 끝났다는 기준 |
|---|---|---|---|
| 0 | 기준 재기 | 앱 밖 (코드 변경 0) | Hermes + 로컬 Qwen 점수가 나옴, 도구·안내문 정리 |
| 1 | loop 뼈대 + `illuminati-agent` 명령 | AIRuntime + 터미널 명령 | 같은 채점기로 돌고 1개 이상 통과 |
| 2 | 도구·안내문을 Hermes식으로 | AIRuntime | 점수 표에 2단계 줄이 생기고 07을 뺀 7개에서 1단계보다 같거나 높음 |
| 3 | 실수 복구 | AIRuntime | 일부러 틀린 호출 시험이 전부 복구됨, 점수 상승 |
| 4 | 긴 대화 줄이기·멈추는 조건 | AIRuntime | 긴 TODO에서 context가 넘쳐도 끝까지 감 |
| 5 | 앱 연결 | Runtime·App 연결부·Settings | 채팅에서 로컬 모델이 파일을 고치고, 백업·Undo가 됨 |
| 6 | TODO worker | AIProjects (기존 경로) | `local-ok` TODO가 diff로 검수 대기에 쌓임 |
| 7 | 점수 맞추기 (계속) | 채점기 | Hermes와 점수 차이 1개 이하 |
| 8 | 클라우드와 같은 도구 | AIRuntime·AIWorkspace·App 연결부 | 로컬도 파일 찾기·터미널·웹·앱 도구를 클라우드와 같은 규칙으로 씀 |

1~4단계는 앱 밖 명령으로 먼저 돌려서 채점기 점수로 확인한다. 앱은 5단계에서 처음 바뀐다.
그래서 1~4단계 동안 앱 사용에는 아무 영향이 없다.

## 0단계: 기준 재기 (코드 변경 0)

할 일:
1. Hermes를 앱과 분리된 폴더에 설치 (`HERMES_HOME`을 따로 둠. 실제 `~/.hermes`는 만들지 않음).
2. 비교용 TODO 8개 (`tools/local_agent_bench/tasks`). 각각 시작 파일, 지시문, 검사 명령, 고치면 안 되는 테스트 파일 목록이 있다.
   - 01 median 버그 · 02 옵션 추가 · 03 여러 파일 이름 바꾸기 · 04 Swift 버그 · 05 깊은 들여쓰기 안 한 곳만 고치기 ·
     06 증상만 보고 버그 위치 찾기 · 07 프로젝트 규칙(`L()`) 따르기 · 08 테스트 돌려서 원인 찾기
3. 채점기 `run.py`: TODO마다 새 임시 폴더에 복사 → 에이전트 실행 → 검사. 검사 통과 + 테스트 파일 그대로일 때만 통과.
   시간, 도구 호출 수, diff 크기를 같이 남긴다.
4. Hermes + 로컬 Qwen으로 8개 실행, 점수 기록 (아래 "점수 기록").
5. Hermes와 OpenCode의 도구 이름·설명·오류 문구·멈춤 규칙을 정리 (LOCAL_AGENT_REFERENCE.md).

## 1단계: loop 뼈대 + `illuminati-agent` 명령

만드는 것:
- `app/modules/AIRuntime/LocalAgent.swift` (새 파일): 로컬 모델 서버의 `/v1/chat/completions`에 `tools`를 주고,
  `tool_calls`가 오면 실행해서 결과를 `tool` 메시지로 붙이고 다시 묻는다. 도구 호출이 없는 답이 오면 끝.
  - Ollama와 MLX·로컬 서버 모두 같은 OpenAI 호환 주소를 쓰므로 한 코드로 된다.
  - 도구 실행은 Runtime이 직접 하지 않는다. `RunConditions`에 넘겨받은 함수(도구 목록, 호출)로 한다.
    지금 `readSkill`/`editSkill`/`folders.read`를 넘기는 방식(`app/macos/RunConditionsApp.swift`)과 같다.
    그래서 권한 판단은 계속 Workspace·ToolHub가 하고, 모듈 규칙("Runtime decides no permission")이 지켜진다.
  - 취소(`DebateCancellation`), 시간 제한은 기존 것을 그대로 쓴다.
- `tools/illuminati_agent/` 터미널 명령: AIRuntime 모듈 + 작은 도구 구현으로 빌드. 채점기에서 Hermes와 똑같이 돈다.
  - 도구는 앱의 `app/resources/workspace_mcp.py`를 MCP로 띄워 그대로 쓴다(읽기·검색·쓰기·고치기, 백업 포함).
  - 검사 실행은 TODO의 등록된 검사 명령 하나(`run_check`)만 준다. 자유로운 쉘은 첫 버전에 없다.

완료 기준: 채점기에서 끝까지 돌고 8개 중 1개 이상 통과. 기존 전체 test 통과.

만든 것 (2026-12-02):
- `LocalAgent.run(model:system:task:tools:send:limits:cancellation:events:)`. 도구는 `LocalAgent.Tool`(이름·설명·인자 schema·실행 함수)로
  받고, 모델은 `Send`(`http(address:)`가 진짜, 시험은 가짜)로 부른다. 답은 한 번에 받는다(stream 없음, 진행 표시는 5단계).
  모르는 도구, JSON이 아닌 인자는 오류로 돌려줘서 모델이 고치게 한다. 도구 호출 40번에 닿으면 도구 없이 정리 답을 한 번 받는다.
  빈 답은 한 번 다시 묻는다. 반복 막기·고치기 맞춤·대화 줄이기는 아직 없다(3·4단계).
- `tools/illuminati_agent/main.swift` + `build.sh`: `zsh tools/illuminati_agent/build.sh` → `/tmp/illuminati-agent/illuminati-agent`(약 20초).
  작업 폴더 하나만 root로 둔 manifest로 `workspace_mcp.py`를 띄우고 `list_files`·`search_files`·`read_document`·`write_file`·`edit_file`만 준다
  (`delete_file`은 안 줌). `--check`로 받은 검사 명령 하나가 `run_check`다. 사건은 JSON 줄로 stdout에 나온다.
  안내문은 아직 짧은 기본 문장이다(Hermes식은 2단계).
- 채점기: `{check_json}` 자리 추가, `agents/illuminati.json`.
  `ILLUMINATI_AGENT_BIN=/tmp/illuminati-agent/illuminati-agent python3 -I tools/local_agent_bench/run.py --agent tools/local_agent_bench/agents/illuminati.json`
- 시험: `runtime_contract.swift`(가짜 모델로 loop 약속), `tools/tests/test_illuminati_agent.py`(명령 + 실제 파일 다리 + 가짜 모델 서버.
  고치기·검사·삭제 없음·폴더 밖 쓰기 거절·임시 폴더 정리). 전체 test에서 명령을 빌드해서 돌린다.

## 2단계: 도구·안내문을 Hermes식으로

Qwen hermes-adapted는 Hermes의 도구로 학습됐다. 이름·인자·설명·결과 모양을 Hermes에 맞추면 그 학습을 그대로 쓴다.

- 로컬 loop가 모델에게 보여 주는 이름만 바꾼다. 실제 실행은 workspace_mcp가 한다(이름 변환표 하나).
  `read_file(path, offset, limit)` → `read_document`, `search_files(pattern, target, path, file_glob, limit)` → `search_files`·`list_files`,
  `patch(path, old_string, new_string, replace_all)` → `edit_file`, `write_file(path, content)` → `write_file`.
- 결과 모양: `read_file`은 `줄번호|내용`, 오류는 `{"error": "..."}`, `patch`는 바뀐 부분 diff.
- 안내문: Hermes의 coding brief를 줄여서 쓴다(먼저 읽기, 도구로 고치기, 고치기 실패하면 다시 읽기, 테스트로 확인, 끝나면 짧게 보고).
  모델 이름과 상관없이 "tool-use enforcement" 블록을 항상 넣는다(Hermes는 이름에 qwen이 있을 때만 넣음).
- `todo_list`는 2단계에서는 빼고, 긴 TODO에서 필요하면 7단계에서 넣는다.
- workspace_mcp.py의 도구 이름과 설명은 바꾸지 않는다(Codex가 같은 파일을 씀).

완료 기준: 1단계 대비 점수 비교 표. 07을 뺀 7개에서 같거나 높음(07은 7단계로 미룸, 아래 결과).

만든 것 (2026-12-02):
- `app/modules/AIRuntime/LocalAgentTools.swift`: `LocalAgent.hermesTools(folder:bridge:)`가 Hermes 이름·인자의 도구 4개를 만든다.
  `bridge`는 앱 파일 다리의 도구 하나를 그 이름으로 부르는 함수라서, 터미널 명령(workspace_mcp)과 5단계의 앱(ToolHub)이 같은 변환표를 쓴다.
  - `read_file` → `read_document`(줄 범위). 음수 offset은 끝에서부터, 폴더를 주면 `list_files`로 목록.
  - `search_files` → 내용은 `search_files`, `target='files'`는 `list_files`. 이름 찾기는 `\.` 같은 regex escape를 떼고 대소문자를 가리지 않는다
    (07에서 모델이 `Banner\.swift`, `banner`로 찾다가 못 찾았다).
  - `patch` → `edit_file`, 결과는 diff. `write_file` → `write_file`. `"20"`, `"true"`처럼 문자열로 온 숫자·참거짓도 받는다.
  - 결과의 경로는 작업 폴더 기준 상대경로다.
  - **Hermes와 다른 점: 코드가 담긴 결과(읽기, 검색 줄, diff)는 JSON이 아니라 평문이다.** JSON으로 주면 Swift의 `\(name)`이
    `\\(name)`로 보이고, 2단계 첫 실행의 07에서 9B 모델이 그 겹친 `\`를 그대로 베껴 써서 코드를 깨뜨렸다(Hermes의 07 첫 실패와 같은 모양).
    오류만 Hermes처럼 `{"error": …}`이다.
- `LocalAgent.codingBrief(folder:check:)`: Hermes coding brief에서 terminal·todo·Git 부분을 빼고, 검사는 `run_check` 하나라고 알려 준다.
  tool-use enforcement 블록은 항상 넣는다. 문구 출처는 THIRD_PARTY_NOTICES.md(Hermes Agent, MIT).
- `illuminati-agent --style hermes|basic`: 기본은 hermes. basic은 1단계 그대로(비교용). 채점기 `agents/illuminati.json`(hermes), `agents/illuminati-basic.json`.
- 시험: `runtime_contract.swift`(가짜 다리로 이름·결과 모양·오류 문구), `test_illuminati_agent.py`(진짜 다리로 Hermes 도구 전체).

결과(아래 "점수 기록"): 7/8로 1단계(8/8)보다 1개 적다. 07을 빼면 두 판 모두 7개 다 통과해서 **바뀐 완료 기준은 채웠다.**
07은 1단계도 반복하면 1/3이라 1단계의 8/8에는 운이 섞였고, 2단계는 0/5라 안내문 탓일 수도 있다.
**사용자 결정 2026-12-02: 07은 지금 쫓지 않고 7단계로 미룬다.** 3·4단계(실수 복구, 대화 줄이기)는 도구·loop 문제를 고치는 단계라
07의 원인(Swift 지식)을 바꾸지 못한다. 채점은 계속 8개 전부 돌리고 07도 기록만 하되, 3~6단계의 완료 판단은 07을 뺀 7개로 한다.
07 실패는 도구 오류가 아니라 Swift 지식 문제다: 전역 `let`이 한 번만 계산되는 것, `"\(name)"` 앞에 공백을 넣어 영어 문장이 달라지는 것.

## 3단계: 실수 복구

작은 모델이 제일 많이 망하는 곳을 loop 쪽에서 받아 준다. workspace_mcp.py는 그대로 둔다.

- 고치기 맞춤: `old_string`이 정확히 안 맞으면 loop가 파일을 읽어 찾는다.
  순서: 정확 → 따옴표·대시·특수 공백 통일 → 줄 끝 공백 무시 → 들여쓰기 무시 → 줄번호 접두어(`12|`) 제거.
  찾은 실제 문자열로 `edit_file`을 다시 부른다(그래서 백업은 그대로 됨). 여러 곳이 맞으면 고치지 않고 위치를 알려 준다.
- 못 찾으면: 가장 비슷한 줄 몇 개를 줄번호와 함께 돌려주고, 같은 파일 3번째 실패부터 "다시 읽거나 write_file로 바꿔라" 안내.
- 이미 고쳐진 경우(`new_string`이 이미 있음): 성공으로 알려 주고 다시 보내지 말라고 함.
- 깨진 호출: JSON이 깨지면 한 번 조용히 다시 묻고, 그래도 깨지면 고쳐서 다시 보내라는 결과를 준다.
  `"20"`→20, `"false"`→false, 문자열로 온 객체 풀기. 없는 도구 이름은 대소문자·`-`·`_tool` 변형을 고쳐 주고, 아니면 목록을 알려 준다.
- 경로 실수: 앞의 `/`가 빠진 절대경로(0단계에서 실제로 봄), 작업 폴더 기준 상대경로를 고쳐 준다. 없으면 같은 이름 파일을 알려 준다(workspace_mcp에 이미 있음).
- 같은 호출 반복: 같은 호출+같은 결과 3번째에 경고, 5번째부터 실행 안 함. 지금 `Answerer.swift`의 반복 감지를 옮겨 쓴다.

완료 기준: 일부러 틀린 호출을 넣는 단위 테스트가 전부 통과, 점수 상승.

만든 것 (2026-12-02):
- 고치기 맞춤(`LocalAgentTools.swift` `HermesFiles.locate`): 정확히 안 맞으면 줄번호 접두어 제거 → 따옴표·대시·특수 공백 통일 +
  줄 끝 공백 무시 → 들여쓰기·공백 수 무시 순서로 줄 단위로 찾는다. 찾으면 파일의 실제 글자로 `edit_file`을 다시 부르고(백업 그대로),
  들여쓰기만 달랐으면 new_string도 파일의 들여쓰기로 옮긴다. 여러 곳이면 고치지 않고 줄번호를 알려 준다.
- 못 찾으면 비슷한 줄 3개(`closest_lines`, 줄번호|내용)와, 같은 파일 3번째 실패부터 "다시 읽거나 write_file로" 안내. 이미 고쳐진 경우는 성공으로 알림.
- 깨진 호출(`LocalAgent.run`): 인자가 깨지면 같은 요청을 한 번 조용히 다시 보낸다(연속으로는 한 번, 한 run에 3번까지).
  그래도 깨지면 고칠 수 있는 것은 고친다(코드 울타리, 끝 쉼표, 빠진 `}`, 두 번 감싼 JSON, `{"arguments": {…}}`), 아니면 오류 결과.
  도구 이름은 대소문자·`-`·`functions.`·`_tool`과 별칭(`edit_file`→patch, `cat`→read_file, `check`→run_check 등, `Tool.aliases`)으로 찾는다.
  인자 이름도 `file_path`, `old_str`/`new_str`, `query` 등을 받는다.
- 경로: 앞 `/`가 빠진 절대경로는 붙이고, `/app/users.py`처럼 `/`로 시작했지만 폴더 안을 뜻한 경로는 다리가 "밖"이나 "없음"이라고 할 때만
  폴더 기준으로 다시 해 본다(새 파일은 그 폴더가 있을 때만).
- 반복: 같은 호출+같은 결과 3번째에 경고, 5번째부터 실행 안 함. 한 도구가 한 파일에서 연속 5번 실패하면 멈추고 정리 답(`Limits.sameFailures`).
- 빈 답이 두 번 오면, 앞서 도구 호출 옆에 쓴 보고가 있으면 그것을 답으로 쓴다(채점 06에서 일을 다 하고 보고한 뒤 빈 답 두 번).
- 시험: `runtime_contract.swift`(메모리 안 가짜 파일 다리로 들여쓰기·줄번호·따옴표·이미 고침·비슷한 줄·3번째 실패·여러 곳·경로·인자 이름,
  loop의 이름 고치기·인자 고치기·반복·연속 실패), `test_illuminati_agent.py`.

## 4단계: 긴 대화 줄이기·멈추는 조건

- 손이 켜진 로컬 답은 context를 64k로 연다(`num_ctx`를 명시. Ollama 기본값으로 두면 짧게 잘림). 손이 없는 답은 지금 예산 그대로.
- 도구 결과 자르기: 파일 읽기 약 2000줄/50KB, 검사 출력은 앞 40% + 뒤 60%로 약 20KB, 검색 50개.
- 예산의 약 75%가 차면: 오래된 도구 결과부터 짧게 바꾸고, 그래도 넘치면 앞쪽 대화를 요약 틀(목표·한 일·남은 일·관련 파일·오류)로 접는다.
  안내문과 첫 지시는 항상 남긴다. 앞쪽을 자주 바꾸면 prompt cache가 깨지므로 접을 때만 바꾼다.
- 멈춤: 도구 호출 상한(기본 40), 반복 차단, 같은 파일 고치기 연속 실패. 멈출 때는 "한 일, 못 한 일, 마지막 오류"를 답으로 남긴다.
  상한에 닿으면 도구 없이 정리 답만 한 번 받는다.

완료 기준: 긴 TODO 하나(채점기에 추가)에서 접기가 일어나고도 통과.

만든 것 (2026-12-02):
- `Limits.contextTokens`(기본 65536). 글자 3개를 token 1개로 셈. 3/4을 넘으면 마지막 4개를 뺀 오래된 도구 결과를 한 줄로 줄이고(절반까지),
  그래도 넘치면 안내문·첫 지시는 두고, 가운데를 요약 틀(한 일 목록·바뀐 파일·마지막 오류·"다시 읽고 고쳐라")로 접는다. `Event.compacted`.
- 앱의 Ollama는 `/api/chat`으로 보내 `num_ctx`를 실제로 준다(`/v1`은 무시함). 모델 한도가 더 짧으면 그만큼.
- 검사 출력은 약 20KB(앞 8K + 뒤 12K). 멈춤은 3단계의 호출 상한·반복 차단·연속 실패.
- 채점기: `09-py-long`(세 파일에 버그 셋, `context_tokens: 12000`으로 접기가 꼭 일어나게). `run.py`는 `{context_tokens}` 자리와 `compactions` 수를 남긴다.

## 5단계: 앱 연결

- 로컬 모델 설정에 "손(파일 고치기)" 켬/끔. 기본은 끔. 끄면 지금과 완전히 같다. 저장 형식은 칸 하나 추가라 예전 `accounts.json`도 그대로 읽힌다.
- `Answerer.ask`: 로컬 + 손 켬 + 작업 폴더가 있을 때만 `LocalAgent`로 간다. 지금의 `workspace_reads` 읽기 loop는 그 경우 건너뛴다.
- 도구 연결: `RunConditionsApp.swift`에서 ToolHub(`ToolHub.workspaceLink`)로 도구 목록·호출 함수를 넘긴다.
  그래서 폴더 권한, 고치기 전 백업, Undo, 검수가 클라우드 AI와 같은 길로 간다. 줄 도구는 읽기·검색·고치기·쓰기·등록된 `test`·`git_diff`.
  삭제·commit·push·publish·`ask_ai`는 안 보인다.
- 진행 표시: "파일 읽는 중", "고치는 중", "테스트 중"을 채팅에 띄운다(`AnswerProgress`).
- 문구는 모두 `L("한국어", "English")`.
- 테스트: 가짜 모델 서버(정해진 tool_calls를 돌려주는 작은 서버)로 loop 전체를 임시 폴더에서 시험. 실제 계정·설정은 안 건드림.

완료 기준: 채팅에서 로컬 모델이 작은 버그를 고치고, Undo로 되돌릴 수 있음. 전체 test 통과.

만든 것 (2026-12-02):
- 설정 → 채팅 → AI별 설정에 **"손 (파일 고치기)"** 칸(로컬 계정만, 기본 끔). 저장은 `localThinking`처럼 계정별 UserDefaults(`LocalHands`),
  `accounts.json`은 안 바뀐다.
- `RunConditions.hands`(`RunConditionsApp.swift`): 손이 켜진 로컬 계정이 **프로젝트나 연결 폴더가 있는 채팅**에서 답할 때(채팅 자기 폴더만 있는
  보통 채팅은 지금처럼 답 하나), 답이 시작될 때 앱의 파일 다리를 연다.
  AIWorkspace의 `WorkspaceFileBridge`가 CLI와 **같은 manifest**(`prepare`)로 `workspace_mcp.py`를 띄운다. 그래서 폴더 권한, 읽기 전용 폴더,
  프로젝트 작업의 백업 확인, 앱 도구(`project_run`, `git_diff`)가 클라우드 AI와 같다. 백업·Undo는 원래처럼 채팅(Solo·ProjectChat)이 답 전에 만든다.
- `Answerer.ask`: 로컬 + 손 켬 + hands가 있으면 `LocalHands.answer` → `LocalAgent.run`. 아니면 지금과 완전히 같다.
  - 도구: Hermes 4개(쓰기 못 하는 답이면 patch·write_file 없음) + 다리가 주면 `run_check`(등록된 `test`) + `git_diff`. 삭제·commit·push·TODO 도구는 없다.
  - 안내문: coding brief + 채팅의 규칙, 최근 대화(8000자까지) + 지금 메시지. 짧은 안내문 모델도 "도구 없음" 대신 "폴더 도구 있음"으로 바뀐다.
  - Ollama는 `/api/chat`(stream 없음, num_ctx 64K, 생각 켬/끔·sampling은 답과 같음, 요청마다 `gate`), 로컬 서버·MLX는 `/v1/chat/completions`(max_tokens 16K).
  - 진행 표시: "파일 읽는 중: calc.py", "고치는 중: …", "테스트 중" 등이 채팅 상태 줄에 뜬다.
- 시험: `runtime_contract.swift`(켬/끔, 답 경로, 읽기 전용, 짧은 안내문 대화), `runtime_app.swift` `testLocalHandsThroughApp`
  (진짜 workspace_mcp로 파일을 읽고 고침, 읽기 전용 연결 폴더는 못 고침).
- 다른 AI 검토(ChatGPT·Gemini) 뒤 고친 것: 상대경로는 작업 폴더 기준 절대경로로 바꿔 보낸다(다리의 root 0은 채팅 자기 폴더라,
  그대로면 `src/x.swift`가 채팅 폴더에 써졌다). 채팅이 스스로 붙이는 자기 폴더·Spaces 폴더만 있는 채팅은 손을 안 쓴다.
  patch·write_file은 작업 폴더가 쓰기 가능할 때만. `/`로 시작한 경로를 폴더 안으로 다시 해 보는 쓰기는 새 파일일 때만.
  답 하나 동안 모델을 내리지 않는다("답마다 내리기"는 답이 끝날 때). 두 대 MLX는 실패하면 멈춘다. 요청 하나의 시간은 15분(생각 켬 30분).
  Stop하면 다리 프로세스도 끝난다. 한 답에 한도보다 많은 호출이 오면 나머지는 실행하지 않는다. 파일을 고치거나 대화를 접으면 반복 기록을 지운다.
  "이미 고침"은 같은 patch가 전에 성공했을 때만. 접은 요약은 첫 지시와 같은 메시지에 붙인다(user가 두 번 연속이면 거절하는 template이 있음).
- 손으로 확인 남음: 설치 앱에서 실제 Qwen으로 채팅 → 고치기 → Undo.

## 6단계: TODO worker

- 손이 켜진 로컬 계정은 `local-ok` 표시가 붙은 TODO만 가져간다. 기존 TODO 보드·스케줄러 흐름을 그대로 쓴다.
- 로컬 모델은 commit하지 않는다. diff를 남기고 검수(다른 AI)가 끝난 뒤 commit한다.

완료 기준: 밤새 돌린 뒤 diff가 검수 대기에 쌓이고, 검수 통과분만 commit됨.

만든 것 (2026-12-02):
- `TodoItem.localOK`(저장은 켰을 때만). AI가 `todo_add`/`todo_edit`의 `local_ok`로 켠다(사용자가 말할 때만). `todo_list`에 보인다.
- 담당 고르기(`TodoChatsApp.crew(local:)`): local-ok이고 손 켠 로컬 계정이 있으면 **로컬이 lead, 클라우드 crew의 lead가 검수자**.
  없으면 원래 클라우드 crew. 클라우드 검수자가 없으면 시작하지 않고 기다린다. 나눈 TODO의 조각에서도 로컬이면 검수자를 둔다.
- 프로젝트 작업(`ProjectChat`): 로컬 lead는 파일 도구·run_check·git_diff만 쓰고 commit하지 않는다(`localWorkNote`).
  답이 끝나면 **검수자(클라우드)가 같은 턴, 같은 백업으로** diff를 읽고, 틀린 것을 고치고, 테스트하고, `git_commit`·`task_done`까지 한다(`localCheckNote`).
  그래서 commit은 검수를 거친 것만 된다. 이후 push는 원래처럼 턴 끝에 한 번. 검수자가 실패하면 변경은 남기고 멈춘다(commit 없음).
- 로컬 lead는 Git 프로젝트에서 일한다. 검수 중 Stop하면 작업 변경은 미커밋 상태로 남는다.
- 2026-12-02 사용자가 직접 고른 로컬(`@로컬` 하나, 또는 방에서 로컬 하나만 체크): 검수자를 앱이 붙인다(`Discussion.localReviewer`:
  체크된 클라우드 먼저, 없으면 "자동으로 부르기" 켜진 클라우드를 AutoPick 순서로, 잠금·로그인·사용량 지킴). 답 위에
  "작업 · Qwen 작업, Claude (자동) 검수"로 보인다. 검수자가 없으면 로컬만 일하고 commit은 안 한다. 로컬이 꺼짐·손 꺼짐·Git 아님이면
  이유를 보여 주고 멈춘다. 실행 중 로컬 오류도 해당 턴에 표시한다. TODO 목록에 로컬만 고르면 손 켠 로컬이 lead,
  자동으로 부르기 켜진 클라우드가 검수(없으면 이유와 함께 기다림). 로컬+클라우드를 함께 체크하고 작업 AI를 안 고른 경우는 그대로 클라우드가 일한다.
  자동 고르기에서 사용자가 끈 로컬 계정은 안 고른다(로컬은 처음에 자동 후보가 아니라서, 꺼짐으로 바꾼 것만 뺀다).
- 시험: `todo_work.swift` `testTodoCrew`(local-ok 담당 고르기, 저장), `project_work.swift` `testLocalLeadPicked`(직접 고른 로컬, 검수자 자동, 손 꺼짐, 로컬만 TODO 목록).
- 손으로 확인 남음: 실제 local-ok TODO 하나를 보드에서 돌려 보기. 보드 화면에 local-ok 표시·스위치는 아직 없다(AI에게 말로 켬).

## 7단계: 점수 맞추기 (계속)

- 같은 TODO 묶음을 Hermes와 Illuminati로 돌려 표로 비교한다. TODO는 실제 프로젝트에서 나온 작은 일로 계속 늘린다.
- 차이가 나는 TODO마다 로그를 비교해서 원인(도구 설명, 오류 문구, 멈춤, 결과 자르기)을 하나씩 고친다.
- 07(2단계에서 미룸): 먼저 안내문만 바꿔 보는 비교(Hermes 도구 + 1단계 짧은 안내문)로 "기존 모양을 따르라" 문장 탓인지 가린다.
  안내문 탓이 아니면 TODO에 프로젝트 규칙(`L()`은 부를 때마다 계산되는 `var`) 힌트를 넣는 방법, 더 큰 로컬 모델, 6단계 검수에서 잡히는지를 본다.
- 그래도 남는 차이가 자유 쉘 때문이면, 그때 읽기 전용 쉘이나 등록 명령 추가를 따로 결정한다.

한 것 (2026-12-02):
- `--style hermes-short`(Hermes 도구 + 1단계 짧은 안내문, `agents/illuminati-hermes-short.json`)로 07만 번갈아 3번씩:
  **Hermes 안내문 0/3, 짧은 안내문 2/3**. 앞의 기록까지 합치면 Hermes 안내문은 07에서 0/9(앱 경로 1번 포함), 짧은 안내문(도구는 Hermes) 2/3, 1단계 2/4.
  실패한 판은 모두 `let retryButtonTitle = L(...)`(한 번만 계산)로 두었고, 통과한 판은 `var retryButtonTitle: String { L(...) }`로 바꿨다.
  → 도구가 아니라 안내문의 "기존 스타일·관례를 따르고 필요한 것만 건드려라"가 `let`을 지키게 만든다는 의심이 맞아 보인다.
- 그 문장만 "필요하면 기존 코드가 쓰인 모양도 바꾸되, 상관없는 리팩터·이름 바꾸기·정리는 하지 말라"로 바꿔 9개 전체 + 07 두 번:
  **07은 0/3**(그중 한 판은 `var retryButtonTitle = "Try again"`만 바꾸고 고치면 안 되는 Language.swift까지 바꿈), 나머지 7개는 전부 통과(합 400초).
  그 문장 하나 탓은 아니어서 **안내문은 2단계 그대로 되돌렸다.** 짧은 안내문 전체(2/3)가 07에 더 맞지만, Hermes 도구 + 짧은 안내문으로
  9개 전체를 아직 안 돌려서 기본값은 안 바꿨다.
- 그래서 `illuminati-hermes-short`로 9개 전체: **8/9, 925초**(07도 147초에 통과, 09만 실패). 지금까지 제일 높고 제일 빠르다.
  → **앱의 손은 짧은 안내문을 쓴다**(`LocalAgent.shortBrief`, `LocalHands.brief`). 터미널 `--style hermes`는 비교용으로 긴 안내문 그대로.
  한 판뿐이라 7단계에서 몇 판 더 돌려 확인한다. 07은 짧은 안내문 3/4가 됐다.
- 앱이 쓰는 Ollama 길을 채점기로 재는 `--api ollama`(`agents/illuminati-app.json`)를 넣었다.

## 8단계: 클라우드와 같은 도구 (2026-12-03)

사용자 결정(2026-12-03): "지능 문제가 아니라 도구가 적다". 로컬 모델에 클라우드 CLI만큼의 도구를 주고, 우선은 모든 로컬 모델에
다 열어 둔다(모델 크기별로 끄고 켜는 건 나중). 손(Settings by AI → 손)은 이제 처음부터 켜져 있고 일반 채팅에서도 쓴다
(채팅 자기 폴더에서 일함). 도구를 못 받는 모델(첫 요청이 도구 호출 전에 실패)은 예전처럼 답 하나로 답한다.

| 도구 | 하는 일 | 규칙 (클라우드와 같음) | 사는 곳 |
|---|---|---|---|
| `find_files`·`list_dir`·`spotlight_search` | 경로 glob·종류·날짜·크기로 찾기, 폴더 보기, Spotlight(내용·PDF) | 답의 연결 폴더 안만, 링크로 밖에 나가지 않음 | AIWorkspace `FileFinder` |
| `terminal` | zsh 명령 | CLI가 쉘을 받는 곳에서만(작성+실행, AI별 터미널 켬, 답의 백업이 만들어진 뒤), sandbox-exec로 쓰기는 쓸 수 있는 폴더·임시 폴더만, `.git`·지식 폴더 금지, 네트워크는 전체 권한일 때만(Codex sandbox와 같음), Full Auto 방어(Git 자격 없음, rm → 휴지통) | AIWorkspace `LocalShell` |
| 고친 뒤 문법 검사 | patch·write_file 결과에 붙음(Python·Swift·JS·JSON·plist·셸) | 연결 폴더 안 파일만, 아무것도 쓰지 않음 | AIWorkspace `LocalShell.syntax` |
| `web_fetch` | 페이지를 글자로 | AI별 웹 켬 | AIRuntime `LocalWeb` |
| `web_search` | 이 Mac의 SearXNG로 검색(키·사용량 없음). 준비 안 됐으면(처음 설치 중 등) 클라우드 AI의 검색으로 대신(구독 사용량) | AI별 웹 켬, 대신 검색은 이 방을 볼 수 있는(Enterprise) 자동 부르기 켠 클라우드 AI만 | AIRuntime `LocalWeb`·`SearXNG`, App `LocalToolsApp` |
| `tool_search`·`tool_call` | 앱의 다른 도구(기억, TODO, ask_ai, Git, Notion·Drive·Mendeley…)를 찾아 부름 | ToolHub가 주는 그대로(허가 카드, Enterprise 잠금) | AIRuntime `LocalHands` |
| `todo_list` | 일의 계획. 긴 일을 접을 때 요약에 다시 들어감 | — | AIRuntime `LocalAgent` |
| `delegate_task` | 읽기 도구만 가진 도우미가 새 context에서 찾아 보고 | 고치지 못함 | AIRuntime `LocalHands` |
| `clarify` | 사용자에게 질문 → 답 끝의 `<needs-you>`로 알림함 | — | AIRuntime `LocalHands` |

loop 쪽도 함께 고쳤다(Hermes 참고): 빈 답은 앞에 온 것(도구 결과, 생각만 함)에 맞는 말로 세 번까지 다시 시키고,
서버가 못 읽고 글로 남긴 호출(`<tool_call>{…}</tool_call>`, Qwen Coder의 `<function=…>`)은 loop가 직접 읽는다(MLX의 "Failed to parse tool call" 빈 답).
`write_file`은 이번 일에서 읽지 않은 기존 파일을 통째로 덮어쓰지 않는다(Hermes의 stale-overwrite 가드).

남은 것: 실제 모델로 새 채점 TODO(조건으로 파일 찾기, 웹에서 찾아 고치기, 앱 도구 쓰기) 재기, 모델 크기별로 켤 도구 정하기,
SearXNG 실제 설치 시간·결과 확인.

## 점수 기록

| 날짜 | 에이전트 | 모델 | 통과 | 총 시간 | 메모 |
|---|---|---|---|---|---|
| 2026-12-02 | Hermes `020e34b` (file·terminal·todo, 최대 40턴) | Ollama `qwen3.5:9b` + num_ctx 65536 | 7/8 | 959초 | 07 실패(아래) |
| 2026-12-02 | Illuminati 1단계 (파일 5개 + run_check, 최대 40번, 짧은 기본 안내문) | 같음 | 8/8 | 651초 | 한 번만 돌림(아래) |
| 2026-12-02 | Illuminati 2단계 첫 판 (Hermes 도구 4개 + run_check, Hermes 안내문, 결과 JSON) | 같음 | 7/8 | 1076초 | 07 실패: `\\(name)` 베낌(아래) |
| 2026-12-02 | Illuminati 2단계 (코드 결과는 평문) | 같음 | 7/8 | 930초 | 07 실패(아래) |
| 2026-12-02 | Illuminati 3·4단계 (실수 복구, 접기; 09 추가) | 같음 | 7/9 | 1612초 | 07 실패, 09 15분 제한(아래) |
| 2026-12-02 | Illuminati 7단계 안내문 문장 하나만 바꿈 | `qwen3.5-9b-64k` | 7/9 | 1975초 | 07·09 실패, 07 따로 0/2 더 |
| 2026-12-02 | **Illuminati 7단계 Hermes 도구 + 짧은 안내문 (앱 기본)** | 같음 | **8/9** | **925초** | 09만 실패 |
| 2026-12-02 | Illuminati 5단계 앱 경로 (`--api ollama`: `/api/chat` + num_ctx 65536) | Ollama `qwen3.5:9b`(64k 사본 아님) | 7/9 | 2162초 | 07 15분 제한, 09 틀림(아래) |

07만 반복 (2026-12-02, 같은 날 같은 모델, 번갈아 돌림. 앞 두 판은 전체 test와 겹쳐 느렸다):

| | 통과 | 시간 |
|---|---|---|
| 2단계 (hermes) | 0/3 | 763초·900초(15분 제한)·900초(제한) |
| 1단계 (basic) | 1/3 | 900초(제한)·**189초 통과**·591초 |

여기에 위 전체 실행까지 합치면 07은 2단계 0/5, 1단계 2/4, Hermes 0/2다.

TODO별 (2026-12-02 Hermes): 01 66초·도구 7 / 02 103초·6 / 03 99초·14 / 04 35초·5 / 05 37초·6 / 06 77초·11 / 07 실패 / 08 189초·22.
- 07은 두 번 다 실패. 첫 번째는 영어 문구를 `"\\(name)"`로 깨뜨림. 두 번째(검사를 결과 기준으로 고친 뒤)는
  `let retryButtonTitle = L(...)`로 둬서 언어를 바꿔도 버튼 글자가 안 바뀜(전역 `let`은 처음 한 번만 계산), 15분 제한에 걸림.
  처음 검사는 `L(...)`을 한 줄로 쓰는 모양까지 요구해서, 변수로 나눠 쓴 맞는 답도 떨어뜨릴 수 있었다. 지금 검사는 동작만 본다.
- 01~06·08은 첫 실행 검사 그대로다. 07은 고친 검사 기준.

TODO별 (2026-12-02 Illuminati 1단계): 01 42초·도구 4 / 02 51초·4 / 03 110초·17 / 04 36초·5 / 05 46초·4 / 06 95초·9 / 07 209초·15 / 08 62초·5.
- 07은 `var retryButtonTitle: String { L(...) }`로 바꿔서 통과(언어를 바꾸면 다시 계산됨). 한국어 문구는 `"\(name) 가 응답을 멈췄습니다"`로 띄어쓰기가 어색했다(검사는 동작만 봄).
- 도구 오류는 8개 합쳐 3번: 없는 경로 2번(`/app/users.py`, `/`), 고칠 문자열이 안 맞음 1번(03). 셋 다 다음 호출에서 모델이 목록을 보거나
  파일을 다시 읽어 스스로 고쳤다. 그 밖에 `run_check`가 실패를 알린 것이 3번(06·07·08, 고치는 중의 정상적인 실패).
- 한 번만 돌린 결과다. 작은 모델은 같은 TODO도 돌릴 때마다 결과가 달라서, Hermes보다 낫다고 말하려면 7단계에서 여러 번 돌려 비교해야 한다.
  Hermes는 자유 쉘과 더 긴 안내문을 쓰고, 도구 호출을 세는 방식(로그 형식)도 달라서 도구 수는 바로 비교하지 않는다.

TODO별 (2026-12-02 Illuminati 2단계 평문): 01 53초·도구 4 / 02 69초·6 / 03 60초·9 / 04 58초·7 / 05 33초·3 / 06 103초·14 / 07 실패 459초·40 / 08 93초·6.
첫 판(JSON): 01 50초·4 / 02 51초·6 / 03 60초·10 / 04 48초·7 / 05 37초·4 / 06 58초·6 / 07 실패 679초·40 / 08 94초·6.
- 07을 빼면 2단계 두 판 모두 7개 전부 통과, 합 397초·470초(1단계 442초). 03에서 patch가 한 번 실패하자 안내문대로 파일을 다시 읽고 고쳤다.
- 07 첫 판: `read_file` 결과가 JSON이라 `\(name)`이 `\\(name)`로 보였고, 모델이 그것을 그대로 써서 코드가 깨졌다 → 코드 결과를 평문으로 바꿈.
- 07 평문 판: `\(name)`은 제대로 다뤘지만 영어 문장 앞에 공백을 넣었고(`" \(name) stopped answering."`), 고치면 안 되는 `Language.swift`의
  끝 줄바꿈을 지웠다. 그 전에 `Banner\.swift`, `banner`로 파일을 못 찾은 것은 이름 찾기를 너그럽게 바꿈.
- 07 반복의 실패는 모두 도구 오류가 아니었다(hermes-1은 도구 오류 0번). 버튼 문구를 `let`, `func`, `{ … }()`로 바꿔 보다가
  `var x: String { … }`(부를 때마다 계산)에 닿지 못했다. 1단계가 통과한 판은 테스트 파일을 읽은 직후 바로 그 모양으로 고쳤다.
- **2단계가 07에서 더 나쁜지는 아직 모른다.** 0/5 대 2/4는 차이가 커 보이지만 판 수가 적다. 의심 가는 것은 안내문의
  "기존 모양을 따르고 필요한 것만 고쳐라"가 `let`을 지키게 만드는 것. 안내문만 바꿔 보는 비교(Hermes 도구 + 짧은 안내문)로 가린다.

TODO별 (2026-12-02 Illuminati 3·4단계): 01 41초·도구 4 / 02 49초·5 / 03 55초·9 / 04 47초·8 / 05 40초·6 / 06 62초·9 / 07 실패 304초·18 / 08 114초·6 / 09 실패 900초(제한)·20.
- **07을 뺀 원래 7개는 전부 통과**, 합 408초(2단계 397·470초, 1단계 442초). 3단계 기준(점수 상승)은 7개가 이미 만점이라 시간으로만 비교된다.
- 06은 일을 끝내고 보고한 뒤 빈 답이 두 번 와서 명령이 "실패"로 끝났다(검사는 통과) → 앞서 쓴 보고를 답으로 쓰게 고침.
- 09(12K token 예산): 접기(오래된 결과 줄이기) 3번, 버그 셋 중 둘을 고친 채 15분 제한. 줄이기를 몇 개씩 자주 해서 매 호출 모델이 앞부분을 다시 읽어 호출당 45초 →
  한 번에 다 줄이게 고침.

TODO별 (2026-12-02 5단계 앱 경로, `/api/chat`): 01 45초·4 / 02 60초·6 / 03 83초·10 / 04 48초·7 / 05 34초·3 / 06 66초·9 / 07 실패 900초(제한)·33 / 08 166초·6 / 09 실패 760초·22.
- 앱이 쓰는 길(모델에 64K 사본 없이 요청마다 num_ctx)로도 **07을 뺀 7개 전부 통과**. Ollama에 `context_length 65536`으로 올라간 것 확인.
- 09: 접기 7번 뒤에도 끝까지 돌았지만(도구 오류 0) 9B 모델이 money.py 고친 것을 스스로 되돌려 틀림. 12K는 일부러 좁힌 값이라 4단계 완료 기준
  ("접기가 일어나고도 통과")은 아직 못 채웠다. 7단계에서 볼 것: 더 큰 모델, 줄인 결과를 다시 읽는 비용(작은 context는 최근 결과 2개만 남기게 고침).

모델 고른 이유: Hermes는 64K context 아래로는 안 돌고, 이 묶음은 같은 모델·같은 서버로 Hermes와 Illuminati를 비교하는 게 목적이다.
`qwen3.5-9b-64k`는 `qwen3.5:9b`에 `num_ctx 65536`만 붙인 Ollama 모델이다(`ollama create`, 무게 파일은 공유).
