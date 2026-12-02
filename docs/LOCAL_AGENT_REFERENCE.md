# Hermes·OpenCode에서 가져올 것 (참고 요약)

[LOCAL_AGENT_PLAN.md](LOCAL_AGENT_PLAN.md)의 2~4단계에서 쓴다. 둘 다 MIT. 읽은 버전:
Hermes Agent `020e34b` (2026-12-02, github.com/NousResearch/hermes-agent), OpenCode 2.4.3 `1aeddc0` (github.com/anomalyco/opencode).
문구는 원문 그대로 옮긴 것이 있다. 가져다 쓸 때는 THIRD_PARTY_NOTICES.md에 둘 다 표기한다.

## 도구 (Hermes, `tools/file_tools.py`, `tools/terminal_tool.py`)

| 이름 | 인자 | 핵심 |
|---|---|---|
| `read_file` | `path`, `offset`(1부터, 음수면 끝에서), `limit`(기본·최대 2000) | 결과 줄 모양 `N|내용`, 약 100K자 넘으면 줄 경계에서 자르고 `next_offset` |
| `search_files` | `pattern`, `target`(content/files), `path`(기본 "."), `file_glob`, `limit`(50), `offset`, `output_mode`, `context` | 내용 검색은 regex, 파일 찾기는 glob. `grep`/`find`도 받아 줌 |
| `patch` | `path`, `old_string`, `new_string`, `replace_all` | 9단계 느슨한 맞춤, 결과로 diff |
| `write_file` | `path`, `content` | 기존 파일은 먼저 읽었어야 함, 부모 폴더 자동 생성 |
| `terminal` | `command`, `timeout`(기본 180초) 등 | 파일 도구가 있으면 "cat/sed/grep 쓰지 말라"가 붙음 |
| `todo_list` | `todos`, `merge` | 3단계 이상 일에 쓰는 목록 |

툴셋: `file` = read_file·write_file·patch·search_files, `terminal` = terminal·process_manage, `todo` = todo_list.

`patch` 설명 (원문): "Targeted find-and-replace edits in files. Use this instead of sed/awk in terminal. Uses fuzzy matching
(9 strategies) so minor whitespace/indentation differences won't break it. Returns a unified diff. Auto-runs syntax checks
after editing. Finds a unique string and replaces it."

## 안내문 (Hermes, `agent/coding_context.py`, `agent/prompt_builder.py`)

- coding brief: "You are a coding agent pairing with the user inside their codebase. Operate like a careful senior engineer."
  세 부분: 먼저 읽고 찾기(없는 이름 지어내지 않기) / 수정은 채팅이 아니라 도구로 / 확인하고 멈출 때 알기.
- 고치기 실패 규칙 (원문): "If an edit fails to apply, re-read the file to get the current exact contents before retrying —
  don't repeat a stale patch. If the same region fails twice, rewrite the enclosing function or file with `write_file`
  instead of attempting a third patch."
- tool-use enforcement (모델 이름에 qwen 등이 있을 때만): "You MUST use your tools to take action — do not describe what you
  would do or plan to do without actually doing it. … Every response should either (a) contain tool calls that make
  progress, or (b) deliver a final result to the user."
- 수정 형식 줄 (qwen·hermes·llama): 새 파일은 `write_file`, 기존 코드는 `patch`의 `old_string`/`new_string`.
- 학습 데이터 형식: 저장되는 trajectory는 `<tools>`, `<tool_call>{"name","arguments"}</tool_call>`, `<tool_response>`, 매 턴
  `<think>…</think>`. 실제 실행은 OpenAI `tool_calls`. Ollama·mlx_lm 서버가 모델 고유 형식으로 바꿔 주므로 우리는 `tools`로 보낸다.

## 고치기 맞춤과 오류 문구

Hermes 순서 (`tools/fuzzy_match.py`): exact → line_trimmed → whitespace_normalized → indentation_flexible → escape_normalized
→ trimmed_boundary → unicode_normalized → whitespace_collapsed → block_anchor·context_aware(줄마다 유사도 0.80 이상).
`old_string`에 붙은 `N|` 줄번호는 먼저 뗌.

OpenCode 순서 (`packages/core/src/tool/plugin/edit.ts`): exact(CRLF→LF) → 따옴표·대시·특수 공백 통일 → 줄 끝 공백 무시. 유사도 맞춤은 없음.
못 찾으면 공백을 무시하고 줄 단위로 위치를 투표해서 가까운 줄 최대 12개를 보여 줌.

우리 3단계는 OpenCode의 안전한 3단계 + Hermes의 들여쓰기 무시·줄번호 떼기까지만 한다(유사도 맞춤은 엉뚱한 곳을 고칠 수 있어 뺌).

오류 문구 (Hermes 원문):
- 못 찾음: "Could not find a match for old_string in the file" + "Did you mean one of these sections?" + 비슷한 곳 최대 3개.
  공백만 다르면 "Whitespace difference detected (→ = tab, · = space)".
- 여러 곳: "Found {n} matches for old_string. Provide more context to make it unique, or use replace_all=True."
- 이미 됨: "File already contains the target text — the edit appears to be already applied to {path}. No write performed; do not re-send this patch."
- 같은 파일 3번째 실패: "This is failure #{n} patching {path}. Stop retrying with variations of the same old_string. …"

## loop 규칙

| | Hermes | OpenCode |
|---|---|---|
| 도구 호출 상한 | 기본 없음(`--max-turns`) | 기본 없음(agent `steps`) |
| 상한에 닿으면 | 도구 없이 "지금까지 한 일 정리" 요청 | 같음(`toolChoice: none`, 도구 목록은 cache 때문에 계속 보냄) |
| 깨진 JSON 인자 | 조용히 2번 다시 묻고, 3번째에 "Invalid JSON arguments … Please retry with valid JSON." | 바로 "could not be parsed as JSON … Reissue the call" |
| 인자 고치기 | — | `"20"`→20, `"false"`→false, 문자열 객체 풀기, null 빼기 |
| 없는 도구 | 대소문자·`-`·`_tool` 고침, 아니면 "Did you mean" + 목록. 3턴 연속이면 멈춤 | "No tool named X is currently available." |
| 같은 호출 반복 | 3번째 경고, 5번째부터 실행 안 함. 같은 파일 같은 곳 읽기는 4번째 차단 | 없음 |
| 결과 자르기 | 도구 하나 100K자(작은 context는 15%), 터미널 50K자(앞 40% + 뒤 60%) | 2000줄/50KB, 쉘은 앞뒤 반씩 |
| 최소 context | 64K (낮추는 옵션 없음) | — |

## 대화 줄이기

- Hermes: 64K 창이면 약 54K에서 접음. 처음 몇 턴과 마지막 10~25K token은 남기고, 중간을 요약(목표, 제약, 한 일, 현재 상태, 막힌 것, 결정, 오류와 해결, 관련 파일).
- OpenCode: 창 − max(15%, 16K)에서 접음. 최근 15K token 유지. 요약 틀: Objective, Requirements, Decisions, Work State, Next Move, Relevant Files(최대 15), Important Context.
  안내문과 AGENTS.md는 요약하지 않고 새로 붙임.

## 0단계에서 직접 본 것

- 9B Qwen이 절대경로 앞의 `/`를 빼고 보내는 일이 있었다(`private/var/...`). Hermes는 그대로 실패시키고, 모델이 몇 번 만에 스스로 고쳤다.
  우리 loop는 3단계에서 이걸 바로 고쳐 준다.
- 새 `HERMES_HOME`에서는 첫 실행 설정 검사가 있다. `--provider custom --base-url`로 넘기면 비대화 모드에서도 돌았다.
- 8개 중 7개 통과(959초). 못 푼 07은 Swift의 "전역 `let`은 한 번만 계산" 같은 언어 지식 문제였다. 도구 사용 자체는 8개 모두 정상이었다.
- 9B 모델이 낸 도구 호출 중 JSON이 깨지거나 없는 도구 이름을 부른 경우는 0번이었다. 오류 결과 36개는 테스트 실패 종료 코드(terminal) 27개, 없는 경로 8개, patch 못 찾음 1개였다.
  그래서 3단계는 경로 고치기와 반복 막기(07에서 도구 호출 42번)를 먼저 한다.
