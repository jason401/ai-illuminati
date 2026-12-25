# Codex app-server: 승인 요청 실측과 설계 (권한 5/6-a)

목표: Codex도 Claude처럼 "물어보고 허용"이 되게, 답을 `codex exec` 대신 `codex app-server`로 받는다.
5/6-a는 실측과 설계안, 5/6-b(아래 "구현")는 앱 코드다.

- 실측: 2026-12-04, `codex-cli 0.173.0-alpha.4.1` (ChatGPT.app 안의 바이너리), 개인 계정(Plus, 정책 없음)과
  학교 계정(Stanford 관리 정책). 스크립트: [`tools/probes/codex_app_server.py`](../tools/probes/codex_app_server.py).
- 스크립트는 계정 폴더의 `auth.json`·`config.toml`·정책 캐시를 임시 `CODEX_HOME`에 **복사해서** 쓰고, 작업 폴더도
  `mktemp -d`다. 계정 폴더에는 아무것도 쓰지 않는다(복사본의 로그인이 갱신되면 경고를 찍는다; 이번 실측에선 없었다).
- 스키마 확인: `codex app-server generate-json-schema --out <dir>` (메서드·파라미터 이름이 버전마다 바뀔 수 있어 이걸로 다시 본다).
- 참고: github.com/openai/codex `codex-rs/app-server/README.md`.

## 결론

1. 승인은 server→client JSON-RPC **요청**으로 온다. 명령은 `item/commandExecution/requestApproval`, 파일 수정은
   `item/fileChange/requestApproval`. 답은 `{"decision": ...}`. 답이 올 때까지 turn은 멈춰 있고 **5분 늦게 답해도** 이어진다.
2. 학교 계정 + `workspaceWrite` + `networkAccess: true`면 **도메인마다** 같은 메서드로 승인 요청이 온다
   (`networkApprovalContext: {host, protocol}`). accept면 200, decline이면 403 + "rejected by user". → exec에서 403이 나던
   원인(물을 수 없음)이 app-server에서는 풀린다.
3. 개인 계정에는 관리 네트워크 정책이 없어서 `networkAccess: true`면 묻지 않고 다 열린다. 네트워크를 끈 채로 두면 모델이
   스스로 권한 상승(`reason` 포함 요청)을 할 때만 묻는다.
4. `turn/interrupt`로 실행 중 명령까지 멈춘다. `codex exec`가 만든 thread id도 app-server `thread/resume`로 이어진다.
5. 설계: **턴마다 app-server 하나를 띄우고 끝나면 닫는다**(지금 exec처럼). 기존 래퍼·프로세스 그룹·취소를 그대로 쓴다.
   승인 요청은 Claude와 같은 `RunConditions.permission`(`NativePermission` → `NativeVerdict`)으로 넘긴다.

## 메서드 표 (이번에 쓴 것)

Client → server (요청, `id` 있음)

| 메서드 | 쓰임 | 실측 메모 |
|---|---|---|
| `initialize` `{clientInfo}` → 다음 `initialized` 알림 | 연결 시작 | 사용량 읽기(`CloudUsage.swift`)와 같은 방식 |
| `configRequirements/read` | 관리 정책 읽기 | 개인 `requirements: null`; 학교 `allowedApprovalPolicies`, `allowedSandboxModes`, `allowedWebSearchModes`, `network{enabled, domains, deniedDomains}` |
| `thread/start` `{cwd, approvalPolicy, sandbox}` | 새 대화 | 결과 `thread.id`(= rollout 세션 id), `thread.path` |
| `thread/resume` `{threadId, cwd, approvalPolicy, sandbox, excludeTurns}` | 이어가기 | 새 프로세스에서도 됨. exec의 `thread_id`도 됨 |
| `turn/start` `{threadId, input:[{type:"text",text}], approvalPolicy, sandboxPolicy, cwd, model?, effort?}` | 한 번의 답 | 결과 `turn.id`. 그림은 `{type:"localImage", path}` (확인 안 함) |
| `turn/interrupt` `{threadId, turnId}` | 취소 | `turn/completed` status `interrupted`, 실행 중 명령도 멈춤 |

Server → client (요청: 반드시 답해야 함, 안 하면 turn이 계속 기다림)

| 메서드 | 주요 파라미터 | 답 |
|---|---|---|
| `item/commandExecution/requestApproval` | `itemId, threadId, turnId, command, cwd, reason?, commandActions, proposedExecpolicyAmendment?, networkApprovalContext?{host,protocol}, proposedNetworkPolicyAmendments?, availableDecisions` | `{"decision": "accept" \| "acceptForSession" \| "decline" \| "cancel" \| {acceptWithExecpolicyAmendment} \| {applyNetworkPolicyAmendment}}` |
| `item/fileChange/requestApproval` | `itemId, threadId, turnId, reason?, grantRoot?` (내용은 없음: 같은 `itemId`의 `item/started` fileChange `changes[{path, kind, diff}]`에서 본다) | `{"decision": "accept" \| "acceptForSession" \| "decline" \| "cancel"}` |
| `item/permissions/requestApproval` | `cwd, permissions{fileSystem, network}, reason` | `{"permissions": {...}, "scope": "turn"\|"session"}` (이번에 오지 않음) |
| `item/tool/requestUserInput`, `mcpServer/elicitation/request`, `item/tool/call`, `account/chatgptAuthTokens/refresh`, `attestation/generate`, 옛 `execCommandApproval`·`applyPatchApproval` | — | 쓰지 않으면 JSON-RPC error로 바로 답한다 (확인 안 함: 실제로 오는 조건) |

Server → client (알림)

| 메서드 | 내용 |
|---|---|
| `thread/started`, `turn/started` | 시작 |
| `item/started` / `item/completed` | `item.type`: `userMessage`, `agentMessage{text, phase}`, `commandExecution{command, cwd, status, exitCode, aggregatedOutput}`, `fileChange{changes, status}` 실측. 스키마에는 `mcpToolCall`, `webSearch`, `reasoning`, `plan`, `contextCompaction`, `imageView`, `imageGeneration` 등도 있음(실측 안 함) |
| `item/agentMessage/delta` | `{itemId, delta}` 글자 조각. 답 하나에 6~70개 |
| `item/commandExecution/outputDelta` | 명령 출력 조각 |
| `thread/status/changed` | 승인 대기 중이면 `activeFlags: ["waitingOnApproval"]` |
| `serverRequest/resolved` | 승인 요청이 처리됨 (앱: 그 요청의 카드를 닫고 답을 보내지 않음) |
| `thread/tokenUsage/updated` | `tokenUsage{total, last}{inputTokens, cachedInputTokens, outputTokens, reasoningOutputTokens}`, `modelContextWindow` |
| `turn/completed` | `turn.status`: `completed` \| `interrupted` 실측, 스키마에는 `failed`도 있음(`turn.error`), `turn.items`에 최종 `agentMessage`(`phase: "final_answer"`) |
| `account/rateLimits/updated`, `mcpServer/startupStatus/updated`, `remoteControl/status/changed`, `account/updated` | 무시해도 됨 |

## 실측 결과

| 항목 | 계정 | 조건 | 결과 |
|---|---|---|---|
| (a) 승인 요청 이름·파라미터 | 개인·학교 | `untrusted`, `touch probe.txt && echo done` | `item/commandExecution/requestApproval`. `command`는 `/bin/zsh -lc '…'`로 감싼 문자열, `cwd`, `commandActions`, `proposedExecpolicyAmendment`, `availableDecisions`. `item/started` commandExecution이 요청보다 먼저 온다 |
| (a) 이유 | 개인 | `on-request`, 네트워크 끔, "막히면 권한 상승해서 다시" | 첫 시도 DNS 실패 후 `reason: "May I retry … outside the sandbox …"`로 요청 → accept → 샌드박스 밖에서 200 |
| (a) 파일 수정 | 개인 | `untrusted`, apply_patch로 파일 만들기 | `item/fileChange/requestApproval` (`reason: null`, 파일 정보 없음) → accept → 파일 생김 |
| (b) accept | 개인·학교 | 위와 같음 | 실행, `status: completed`, 파일 생김 |
| (b) decline | 개인·학교 | 같음 | `status: declined`, 명령 안 돎, **turn은 이어져** 모델이 "막혀서 안 돌았다"고 답함. `availableDecisions`에 `decline`이 없어도 받아들임 |
| (b) cancel | 개인 | 같음 | `status: declined` + turn이 곧바로 `interrupted`로 끝남 |
| (c) 도메인 승인 | **학교** | `workspaceWrite` + `networkAccess: true`, `on-request`, curl pypi.org | `itemId: "network#local#https#pypi.org#443#…"`, `reason: "Network access to pypi.org requires approval"`, `networkApprovalContext{host:"pypi.org", protocol:"https"}`, 제안 `allow`/`deny` → accept면 200 |
| (c) 도메인 거절 | 학교 | example.com, decline | `exitCode: -1`, 출력 `CONNECT tunnel failed, response 403 … rejected by user` |
| (c) 구현 인자 그대로 | 학교 | `--app-config`: `app-server -c sandbox_mode="workspace-write" -c approval_policy="on-request" -c sandbox_workspace_write.writable_roots=[work] -c …exclude_slash_tmp=true -c …exclude_tmpdir_env_var=true -c sandbox_workspace_write.network_access=true`, thread/turn에는 `cwd`·입력만 | pypi.org: 같은 도메인 승인 요청 → accept → 200. example.com: decline → 403 `rejected by user`. `turn/start.sandboxPolicy` 없이도 같다 |
| (c) `acceptForSession` | 학교 | 같은 호스트 두 번 | 두 번째는 묻지 않음(200, 200) |
| (c) `applyNetworkPolicyAmendment` allow | 학교 | 같은 호스트 두 번 | 두 번째 묻지 않음. **`CODEX_HOME/rules/default.rules`에 `network_rule(host="pypi.org", … decision="allow")`가 영구 저장됨** |
| (c) 개인 네트워크 | 개인 | `networkAccess: true` | 묻지 않고 200 (관리 정책 없음). `false`면 DNS 실패, 묻지 않음 |
| (d) 스트리밍 | 개인 | | 위 알림 표대로. 최종 답은 마지막 `item/completed` agentMessage 또는 `turn/completed.turn.items`의 `final_answer` |
| (e) 취소 | 개인 | `sleep 60 && touch late.txt` 시작 3초 뒤 `turn/interrupt` | 즉시 `turn/completed` `interrupted`, 60초 뒤에도 `late.txt` 없음(명령도 멈춤) |
| (f) 이어가기 | 개인 | 첫 turn 후 서버 종료 → 새 서버 `thread/resume` | 앞 턴 명령을 정확히 기억. `codex exec --json`이 만든 thread id도 `thread/resume`로 이어짐(PELICAN 시험) |
| (g) 늦은 답 | 개인 | 승인에 300초 뒤 답 | 기다렸다가 실행, 정상 완료 |
| stdin EOF | 개인 | stdin을 닫음 | app-server가 스스로 종료(exit 0) |
| 학교 경고 | 학교 | | stderr에 `windows.sandbox` 요구값 경고(맥에서는 영향 없음) |

### 후속 실측 (2026-12-04, 권한 리뷰 후속 3, 같은 버전)

스크립트: `codex_app_server.py --interrupt-pending 3`, `--resume`/`--again --resume-prompt same`, `--config`.

| 항목 | 계정 | 조건 | 결과 |
|---|---|---|---|
| 승인 대기 중 `turn/interrupt` | 개인·학교 | `untrusted`, `touch probe.txt && echo done`, 승인 요청이 오자마자 interrupt, 3초 뒤 `accept` | interrupt 응답(`result: null`) → **곧바로** `turn/completed` `interrupted` → `serverRequest/resolved {requestId}`. 앱의 답을 기다리지 않는다. 3초 뒤 보낸 `accept`는 **무시**(응답·오류 없음), 명령은 **안 돎**(15초 뒤에도 파일 없음), `item/completed`도 오지 않음 |
| `acceptForSession` 유지: 같은 app-server | 개인(명령)·학교(도메인) | 첫 turn `acceptForSession` → 같은 서버에서 같은 명령의 둘째 turn | 둘째 turn은 **묻지 않음**(승인 요청 0) |
| `acceptForSession` 유지: 새 app-server + `thread/resume` | 개인(명령)·학교(도메인 example.org) | 첫 turn `acceptForSession` → 서버 종료 → 새 서버 `thread/resume` → 같은 명령 | **다시 묻는다**(승인 요청 1). 세션 허용은 프로세스 메모리에만 있다. 학교는 앱과 같은 모양(`--app-config`: `thread/resume`에 `-c`만, approval·sandbox 파라미터 없음)으로 다시 확인해도 같음 |
| 정책 deny 도메인 | 학교 | `--app-config --network`, 정책 deny 목록의 한 도메인에 curl | **카드(승인 요청) 없이 바로 막힘**: `exitCode -1`, `CONNECT tunnel failed, response 403`, 출력 `domain is explicitly denied by policy and cannot be approved from this prompt` |
| 정책 deny 도메인을 앱 허용 목록에 | 학교 | 위 + `-c features.network_proxy={enabled=true, domains={"<그 도메인>"="allow"}}` | 똑같이 바로 막힘(deny가 이김), 승인 요청 없음 |
| 와일드카드 허용 | 학교 | `domains={"*.example.com"="allow"}`, `www.example.com`과 `example.com`에 curl, decline | `www.example.com`은 **묻지 않고 200**, `example.com`(apex)은 **물음** → decline → 403 `rejected by user`. `*.host`는 하위 도메인만 |

앱에 미치는 것:
- Stop: 앱은 열린 카드를 닫고 `decline`을 보내지만 Codex는 이미 turn을 끝내고 요청을 정리했다. 그 decline도 무시되고, Stop 뒤
  허용이 가더라도 명령은 돌지 않는다(앱은 보내지 않는다). 가짜 서버(`runtime_contract` `stopask`)를 이 순서로 바꿨다(턴을 끝내기 전 1초 동안 앱이 보낸 것을 모두 기록해, Stop 뒤 허용이 나가면 테스트가 잡는다).
- 도메인 카드의 `acceptForSession`은 **한 답 안에서만** 남는다(턴마다 app-server). 다음 답에서도 묻지 않게 하려면 카드의
  '이 채팅 동안'·'항상'(앱 규칙 → 다음 답의 허용 목록)으로 간다. 지금 설계와 같다.
- 정책 deny 도메인은 카드가 오지 않으니 앱이 할 일이 없다. 사용자가 허용 목록에 넣어도 열리지 않는다.
- 사용자 '허용 도메인'의 `*.host`는 proxy에서도 하위 도메인만 연다(apex는 따로 넣어야 함).

학교 정책(`configRequirements/read`): approval `on-request`/`untrusted`, sandbox `read-only`/`workspace-write`,
reviewer `user`/`auto_review`, web search `cached`/`disabled`, network 관리 켜짐(도메인 규칙 159개, 거부 목록 159개).
정책 밖 값(`danger-full-access`, `never`)을 thread/turn에 보냈을 때의 동작은 확인 안 함.

## 지금 exec 경로와의 대응

`Answerer.swift` codex 분기 + `Workspace.swift` codex 분기 + `StreamParser`(codex) + `NativeSessions`·`TokenUsage`:

| 지금 (exec) | app-server |
|---|---|
| `codex [-c …] exec --json --skip-git-repo-check -C dir -o out "prompt"` | `codex app-server [-c …]` (같은 `-c` 설정; `exec`, `--json`, `-o`, `-C`, 프롬프트는 빠짐) → `initialize` → `thread/start {cwd}` → `turn/start {input}` |
| `exec resume <id>` | `thread/resume {threadId}` (같은 id) |
| `--sandbox read-only`, `-c sandbox_mode=…`, `-c approval_policy=…` | 그대로 `-c`로 두거나 `thread/start.sandbox`·`approvalPolicy`, `turn/start.sandboxPolicy`로. **하나만** 쓴다(아래 설계) |
| `--search` / `-c web_search=…` | `-c web_search=…` (app-server에는 `--search` 옵션 없음) |
| `--image path` | `input`에 `{type:"localImage", path}` (확인 안 함) |
| `-c developer_instructions=…` | `thread/start.developerInstructions` 또는 그대로 `-c` |
| JSON `thread.started{thread_id}` (NativeSessions, CloudModels) | `thread/start` 결과 `thread.id` |
| `item.started` command_execution/mcp_tool_call/web_search/file_change → 활동 표시 | `item/started` `commandExecution`/`fileChange`(실측), `mcpToolCall`/`webSearch`(스키마 이름, 실측 안 함) |
| `item.completed` agent_message → `.text` | `item/agentMessage/delta`로 글자 단위 표시 가능(Claude처럼), 끝은 `item/completed` agentMessage |
| `turn.completed{usage}` (TokenLedger) | `thread/tokenUsage/updated`의 `last`/`total` |
| `turn.failed`, `error` | `turn/completed` status·`error`, `error` 알림 |
| `-o outFile` 최종 답 | `turn/completed.turn.items` 중 `phase: "final_answer"` |
| 프로세스 끝 = 답 끝 | `turn/completed` = 답 끝 → stdin 닫기(스스로 종료) → 남으면 그룹 kill |

## 설계안

### 턴마다 app-server 하나 (권장)

- 한 번의 `Answerer.ask`가 지금처럼 프로세스 하나를 띄운다: `run.wrapper`(project_process.py) + `processGroup` + `DebateCancellation`
  그대로. 인자만 `exec …` 대신 `app-server` + 같은 `-c` 설정.
- 순서: `initialize` → `initialized` → `thread/start`(새 세션) 또는 `thread/resume`(세션 있음) → `turn/start` → 알림을
  `StreamParser`(새 codex app-server 갈래)로 → `turn/completed`에서 stdin 닫기. 짧은 유예 뒤에도 살아 있으면 지금처럼 그룹 kill.
- 취소(Stop/Esc, 시간 초과): 먼저 `turn/interrupt`, 1~2초 안에 `turn/completed`가 없으면 `DebateCancellation.end`.
- 상주 서버(여러 채팅이 한 서버 공유)는 지금은 하지 않는다: 계정마다 `CODEX_HOME`이 다르고, 래퍼·작업 폴더·`-c` 설정이 답마다
  다르며(Workspace 분기), 취소·고아 프로세스 정리를 새로 만들어야 한다. 시작 비용은 실측에서 `thread/start`까지 0.1초,
  MCP 준비 1초 안팎이라 턴마다 띄워도 된다.
- 설정은 `Workspace.swift`가 만드는 `-c` 목록을 그대로 쓰고, `thread/start`·`turn/start`에는 `cwd`와 입력만 보낸다
  (정책 확인 `CodexPolicy`가 한 곳에 남는다). `turn/start.sandboxPolicy`는 쓰지 않는다. 학교 계정에서 이 방식(`-c`만)으로
  도메인 승인 요청·accept 200·decline 403을 확인했다(실측 결과 표 "구현 인자 그대로"). MCP `-c` 설정까지 붙인 전체 목록은 확인 안 함.
- 네트워크: 승인 경로가 붙은 뒤에만 학교 `workspace-write`에서 `sandbox_workspace_write.network_access=true`로 바꾼다(지금 주석의
  "exec cannot ask" 이유가 없어짐). 개인은 관리 정책이 없어 `true`면 묻지 않고 다 열리므로 **개인은 false 유지**하고 권한 상승
  요청(`reason`)으로 묻게 한다. 이건 다음 단계에서 정한다.

### 승인 요청 → `RunConditions.permission`

`SteerLink.respond`(Claude `can_use_tool`)와 같은 모양: 요청마다 다른 스레드에서 `run.permission`을 불러 카드가 기다리는 동안에도
알림을 계속 읽는다. 답은 JSON-RPC `{"id": <요청 id>, "result": …}`.

| 요청 | `NativePermission` | 허용 | 거절 |
|---|---|---|---|
| commandExecution, `networkApprovalContext` 있음 | `tool: "SandboxNetworkAccess"`, `input: ["host": host]`, `summary: reason` (Claude sandbox의 도메인 질문과 같은 이름 → 같은 카드·허용 도메인 목록·자동 승인 규칙) | `acceptForSession` (같은 답 안에서 같은 호스트 재질문 없음) | `decline` |
| commandExecution (그 밖) | `tool: "Bash"`, `input: ["command": 감싸기를 벗긴 전체 명령, "cwd": cwd]`, `summary: reason`, `blockedPath`: 없음 (아래 "복합 명령") | `accept` | `decline` |
| fileChange | `tool: "Edit"`(새 파일이면 `"Write"`), `input: ["file_path": …, "diff": …]` — 같은 `itemId`의 `item/started` `changes`를 기억해 두고 채움. 여러 파일이면 카드 하나 | `accept` | `decline` |
| 그 밖 서버 요청 | 묻지 않음 | — | JSON-RPC error(지원 안 함). 답을 안 하면 turn이 멈춘다 |

- `NativeVerdict.deny(message)`의 이유 문장은 Codex에 전할 칸이 없다(`decline`에는 메시지가 없다). 모델은 "rejected by user"만 본다.
- `cancel`은 쓰지 않는다(turn 전체가 끝남). 사용자가 Stop을 누르면 `turn/interrupt`로 간다.
- `applyNetworkPolicyAmendment`·`acceptWithExecpolicyAmendment`는 쓰지 않는다: 계정 폴더의 `rules/default.rules`에 영구 저장되어
  앱의 "기억한 권한" 화면 밖에서 남는다. "항상 허용"은 앱 쪽 목록(허용 도메인, PermissionRules)에 두고 매번 `accept`로 답한다.
- `over`: `turn/completed`가 오면 true (카드를 닫는다). `call`: 지금 `NativePermission.call`과 같은 호출 id.
- 자동 승인 타이머·userOnly 검사·잘린 긴 명령 제외는 `NativePermission` 이후 단계(AIProjects)가 이미 하므로 그대로 적용된다.
- 복합 명령: `accept`는 요청 하나, 곧 `command` 전체를 허용한다. `commandActions`는 `a && b`를 동작 여러 개로 나눠 줄 뿐이라
  첫 항목만 카드·규칙에 넘기면 `ls && rm -rf x`가 `ls` 허용 규칙으로 통과한다. 그래서 카드와 규칙 검사에는 `command`에서
  `/bin/zsh -lc '…'` 감싸기만 벗긴 **전체 명령**을 넘긴다(Claude Bash와 같은 문자열 → 기존 복합 명령 검사 그대로). 감싸기 모양이
  예상과 다르면(벗길 수 없으면) 감싼 문자열 그대로 보여 주고 자동 승인하지 않는다. `commandActions`는 카드의 보조 설명에만 쓴다.

### 다음 단계 제안 (5/6-b 이후)

1. AIRuntime: codex app-server 실행 갈래(턴마다 프로세스, 알림 → `StreamParser`, 최종 답·토큰·세션 id) + 계약 테스트
   (가짜 app-server가 승인 요청을 보내는 스크립트). 승인 없이도 지금 exec와 같은 답을 내는지부터.
2. 승인 요청 → `RunConditions.permission` 연결, 거절·취소·늦은 답 테스트.
3. Workspace: 학교 `workspace-write`에서 네트워크 켜기(승인이 붙은 뒤), 개인은 정책 결정. → 5/6-c (아래 "학교 network").
4. 설치 앱에서 학교·개인 손 확인 후 exec 경로 제거 여부 결정.

## 구현 (5/6-b, 2026-12-04)

- `app/modules/AIRuntime/CLICodexAppServer.swift`: progress가 있는 Codex 답(사용자가 보는 답)만 app-server로. progress 없는
  호출(검수 보조, 요약 등)은 exec 그대로. `CodexAppServer.plan`이 다 만든 exec 인자를 `-c` 설정 + `app-server`로 바꾼다
  (`--sandbox`→`-c sandbox_mode`, `--search`→`-c web_search="live"`(이미 `-c web_search`가 있으면 그 값),
  `-C`→`thread/start.cwd`, `--image`→`localImage`, `--ephemeral`→`thread/start.ephemeral`, `exec resume <id>`→`thread/resume`).
  모르는 인자가 있으면 exec로 둔다.
- 알림은 exec 이벤트 모양으로 바꿔 적는다(`thread.started`, `item.started`/`item.completed`, `turn.completed{usage}`,
  `turn.failed`, `context_compacted`). 그래서 `NativeSessions.observe`, `CloudModels.logged`(rollout의 turn_context),
  `TokenLedger.recordApp`(ephemeral만; 새 thread의 `tokenUsage.total`), `StreamParser`가 바뀌지 않았다. 글자 조각
  (`item/agentMessage/delta`)은 Claude처럼 바로 보여 준다. 최종 답은 `final_answer`, 없으면 마지막 agentMessage(exec `-o`와 같음).
  `thread/start` 결과의 `model`은 쓰지 않는다(설정한 모델일 뿐, 실제 모델은 로그에서).
- 승인: `RunConditions.permission`이 있으면(앱: full access 아닌 member Codex, `RunConditionsApp.swift`) `approval_policy`
  `never`를 `on-request`로 바꾼다(Claude의 `dontAsk`→`manual`과 같은 자리). danger-full-access(full auto)와 이미 묻는 정책
  (학교 `on-request`)은 그대로. 요청 → `NativePermission`: 명령은 `Bash`(감싸기 벗긴 전체 명령, `description`=reason,
  suggestions `Bash(<명령>)`), 감싸기를 못 벗기면 `Codex command`(카드 "도구 사용", 자동 승인 안 함), 도메인은
  `SandboxNetworkAccess`(suggestions `WebFetch(domain:<host>)`, 허용=`acceptForSession`), 파일은 `Write`/`Edit`(`item/started`
  fileChange의 경로·diff; 경로를 모르거나 `grantRoot`(폴더 전체)를 달라는 요청은 묻지 않고 `decline`). 거절·카드 없음·답이 끝난
  뒤는 `decline`. elicitation은 `{"action":"decline"}`, 그 밖 서버 요청은
  JSON-RPC error.
- 취소(Stop/Esc, 시간 초과): 이 프로세스는 `DebateCancellation`에 붙이지 않고(붙이면 바로 죽음) 대기 루프가 `turn/interrupt`
  → 최대 2초 → `DebateCancellation.end`. Stop이 시작되면 열린 카드를 닫고 `decline`을 보내며, 그 뒤 허용은 보내지 않는다.
  허용은 Stop이 먼저 잡는 잠금 안에서 쓰기 순서에 올라가서 `turn/interrupt`보다 늦게 나가지 않는다. turn id는 `turn/started`
  알림에서도 받아서 `turn/start` 답보다 먼저 Stop해도 interrupt한다(2026-12-04 리뷰 반영).
  turn이 끝나고 입력을 닫은 뒤 3초 넘게 살아 있으면 끝낸다. 쓰기는 따로 순서 큐에서 하므로(상태 lock 밖) 서버가 입력을 안
  읽어도 Stop은 막히지 않는다. `turn/completed` `completed` 없이 서버가 끝나면(종료 코드 0이어도) 실패로 본다.
- 학교 full auto(정책 때문에 workspace-write + on-request)는 `guarded`라 permission이 없어 지금처럼 모두 decline된다.

### 앱 경로 실측 (개인 계정 codex-main 복사본, 0.173.0-alpha.4.1)

임시 harness(커밋 안 함)가 `Answerer.ask`를 progress·permission과 함께 불렀다. 인자는 project-chat-off와 같은
`workspace-write` + network false + `approval_policy="never"`(→ on-request로 바뀜).

| 항목 | 결과 |
|---|---|
| 명령 승인 왕복 | curl pypi.org가 샌드박스에서 막힘 → `Bash` 질문(`command: curl -sS -o /dev/null -w '%{http_code}' https://pypi.org/simple/`, reason "…outside the sandbox?") → allow → 답 `200`, 12초. 모델 `gpt-6.2-sol`(로그), 세션 id 보고 |
| 거절 | 같은 질문 → deny → 답 `BLOCKED` |
| 이어가기 | 그 thread를 `thread/resume`(`-c`만, 파라미터에 sandbox·approval 없음)로 → 앞 명령 정확히 기억. resume 뒤에도 같은 승인 질문이 오고 allow → 200 |
| 취소 | `sleep 60 && touch late.txt` 승인 후 실행 중 Stop → 1.3초 만에 `Cancelled`, app-server 남지 않음 |

## 학교 network (5/6-c, 2026-12-04)

실측(학교 계정 codex-1792083419 복사본, 0.173.0-alpha.4.1, `tools/probes/codex_app_server.py --app-config [--config …]`과
`Answerer.ask` 임시 harness(커밋 안 함)):

| 조건 | 결과 |
|---|---|
| app-server, `network_access=true`, pypi.org, `acceptForSession` | 도메인 승인 요청(`networkApprovalContext{host:"pypi.org"}`) → 200 |
| app-server, **`network_access=false`**, pypi.org, accept | **똑같이 묻고 200**. 관리 proxy(`[experimental_network] enabled = true`)는 `network_access`와 상관없이 켜져 있다 |
| exec, `network_access=false` (지금까지의 exec 설정) | 같은 도메인 승인 → exec는 답 못 함 → 403 `approval request failed`. true일 때와 같다 |
| `-c 'features.network_proxy={enabled=true, domains={"pypi.org"="allow"}}'` + `network_access=true` | pypi.org는 **묻지 않고 200**, example.com은 묻는다(decline → `rejected by user`) |
| 같은 허용 목록 + `network_access=false` | pypi.org도 묻는다: 허용 목록은 network가 켜졌을 때만 먹는다 |
| `features.network_proxy.domains`만 (`enabled` 없이) | 무시됨(pypi.org 물음) |
| 정책이 deny한 호스트(axess.stanford.edu)를 허용 목록에 넣음 | 모델이 "blocked"라며 명령을 돌리지 않음(정책 deny 목록을 모델이 앎). 문서상 deny가 이김 |
| 앱 경로(harness: `Answerer.ask` + progress + permission, 아래 구현과 같은 `-c`, MCP 뺌) | pypi.org 카드 없이 200, example.com만 `SandboxNetworkAccess {host}` 질문(suggestions `WebFetch(domain:example.com)`) → allow면 `200\n200`(8초), deny면 명령 거절. 계정 복사본에 `rules/` 안 생김 |

구현:
- `CodexPolicy.managesNetwork`: 정책 글 중 `[experimental_network]`/`[network_proxy]` 아래 `enabled = true`가 있으면 true.
- `Workspace.swift` Codex 샌드박스 분기: shell이 있고 `managesNetwork`면 `-c features.network_proxy={enabled=true, domains={…}}`.
  목록은 Claude sandbox와 같은 `SandboxDomains.merged`(기본 12개 + 사용자 '허용 도메인' + 카드에서 기억한 `WebFetch(domain:)`,
  웹 꺼진 AI는 기억한 것 빼고). `network_access`는 여기서 false 그대로(exec는 물을 수 없음).
- `CodexAppServer.plan`: 승인 핸들러와 관리 정책이 허용한 승인값이 있고, `workspace-write`와 `features.network_proxy`를 쓸 때
  `network_access=true`. 관리 proxy가 없으면(개인) 켜면 묻지 않고 다 열리므로 그대로 false(권한 상승 `Bash` 질문으로 묻는다).
  터미널이 켜진 학교 Full auto에서 정책이 full access를 막으면 카드 모드의 샌드박스와 환경을 쓴다.
  답을 시작할 때 타이머가 켜져 있어야 승인 핸들러가 붙고 네트워크 허용 목록이 적용된다. 진행 중 처음 켜면 다음 답부터 적용된다.
  승인 핸들러가 붙은 답은 새 승인 요청마다 타이머를 확인한다. 터미널이 꺼져 있으면 기존 카드 모드의 승인 규칙을 따른다.
- 카드: 기존 `SandboxNetworkAccess` → AskLink "네트워크 접속", 허용은 `acceptForSession`, "항상 허용"은 `WebFetch(domain:)` 규칙 →
  다음 답부터 허용 목록에 들어감. 자동 승인 타이머 대상.
- exec로 도는 호출(progress 없음)은 network false 그대로라 정책 proxy가 묻는 순간 403(전과 같음).
- 설치 앱에서 학교 Full auto의 네트워크 카드를 확인하려면 터미널과 타이머를 켜고, 앱의 허용 목록에 없고 관리 정책이
  차단하지 않는 도메인에 접속하는 새 답을 시작한다. 기본 `pip install`의 PyPI 호스트는 허용 목록에 있다.


- MCP 도구(`mcp_servers.illuminati`) 호출의 승인·elicitation이 app-server에서 어떻게 오는지, `mcpToolCall` 항목의 실제 필드.
- 웹 검색 항목(`webSearch`)의 실제 필드와 `cached` 모드 동작.
- `turn/completed`의 `failed` 모양(로그인 만료, 사용량 초과 등).
- `item/permissions/requestApproval`, `item/tool/requestUserInput`이 실제로 오는 조건.
- 설치 앱에서 실제 카드 화면(학교 도메인 카드 포함; 앱 경로는 harness로만 확인), MCP 설정까지 붙인 전체 `-c` 목록.
- 그림 입력(`localImage`), `turn/steer`(답 도중 말 걸기), `effort`·`model` 덮어쓰기.
- 정책 밖 값(학교에서 `danger-full-access`, `never`)을 보냈을 때의 오류 모양.
- 한 시간 넘는 turn, 로그인 토큰 갱신 중의 turn.
