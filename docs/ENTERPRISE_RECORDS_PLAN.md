# Enterprise 방 기록·세션 격리 — 계획 (2026-12-06, 구현 안 함)

원칙(사용자): Enterprise 방이 다루는 데이터는 Enterprise가 아닌 AI가 접근하지 못하게.

## 지금 상태

- `memory/enterprise.json`: **봉인됨** (AES-GCM, 키는 로그인 Keychain "AI Illuminati Enterprise Memory",
  `EnterpriseSeal.swift`). 키를 못 읽으면 파일은 그대로 두고 Enterprise 사실 저장만 실패.
- 아직 평문: Enterprise 방의 `chats/<id>.json`, `.work/`, `.assets/`, `~/.ai-illuminati/rooms/<id>`(NativeSessions),
  Enterprise 계정 폴더 `~/.ai-illuminati/accounts/<id>/`(Claude `projects/*.jsonl`, Codex `sessions/` 기록).
- `Enterprise.closedReads`가 Claude(Read 금지·sandbox denyRead)와 로컬 셸(Seatbelt)은 막는다.
  **Codex, agy, full access Bash**는 디스크를 그대로 읽는다(full access sandbox 없음은 사용자 결정, 유지).

## 선택지

| | A. 앱이 쓰는 파일 봉인 | B. AI가 못 받는 위치로 옮기기 | C. 그대로 두고 규칙만 |
|---|---|---|---|
| 방법 | `chats/<id>.json`을 enterprise.json처럼 AES-GCM. 같은 Keychain 키(또는 조직별 키) | Enterprise 기록을 다른 폴더(예: `~/Library/Application Support/AI Illuminati Enterprise/`)로 | closedReads 유지, Codex는 `--sandbox` 읽기 제한이 생기면 적용 |
| 막는 것 | 직접 읽기 전부 | 아무것도 못 막음: 같은 사용자 권한이면 어느 폴더든 읽힘 | Claude·로컬만 |
| 비용 | 읽기·쓰기 경로마다 복호화, 키 없으면 방이 안 열림 | 경로만 바꿈 | 없음 |

**B는 단독으로는 효과 없음**(macOS는 같은 사용자의 다른 프로세스를 폴더로 구분하지 않음; TCC 보호 폴더는 앱도 같이 못 씀).
**권장: A**, 단 `.work/`(AI가 일하는 폴더)는 대상 밖 — 그 방의 AI가 평문으로 읽고 써야 하므로 봉인할 수 없다.

## A를 할 때 영향받는 곳

- **채팅 저장(ChatStore, AIChatRecords `ChatPaths`)**: 읽기·쓰기 한 곳(디코드 전·인코드 후)에서 봉인/해제. 키를
  AIChatRecords도 써야 하므로 `EnterpriseSeal`을 AIAccounts(둘 다 import함, "Enterprise lock" 담당)로 옮기고 public
  이름은 MODULES.md에 이유. 키 없음 = 방 목록에는 제목 없이 "잠김(키 없음)"으로, 내용은 보존·수정 금지.
- **제목·사이드바**: 목록이 매번 전체 파일을 여는 구조면 비용↑. 제목·잠금만 담은 평문 색인을 따로 둘지 결정 필요
  (제목도 민감하면 색인도 봉인).
- **검색(ChatSearch, sidebar 검색)**: 이 Mac에서만 Enterprise 포함 검색 → 메모리에서 복호화 후 검색, 디스크 색인
  안 만듦. AI 채팅 검색(search_chats)은 지금도 Enterprise 제외라 변화 없음.
- **iPhone(AIRemote/RemoteChats)**: 127.0.0.1 서버가 앱 메모리의 값을 보냄 → 영향 없음(전송은 기존 그대로).
- **동기화(DeviceSync, iCloud)**: `includeSchool` 켠 경우에만 Enterprise 방 사본이 iCloud로 감. 사본이 평문이면
  구멍 → 사본도 봉인해야 하고, 다른 Mac에 같은 키가 필요(iCloud Keychain 동기 item 또는 사용자가 옮김). 가장 큰
  설계 부담. 대안: Enterprise 방은 동기화 금지로 단순화.
- **손 넘김(계정 간 handoff, NativeSessions)**: 앱이 기록에서 요약을 만들어 넘기므로 앱 메모리 경로는 영향 없음.
  `rooms/<id>` 세션 파일은 CLI가 직접 읽고 써야 해서 봉인 불가 → C(규칙)만 가능.
- **Enterprise 계정 CLI 세션 파일**(`accounts/<id>/projects/*.jsonl`, `sessions/`): CLI가 평문으로 써서 앱이 봉인
  불가. 할 수 있는 것: (1) 답이 끝나면 해당 방의 세션 파일을 지우고 resume는 앱 요약으로(이어 말하기 품질↓),
  (2) 다른 계정 폴더 전체를 closedReads에 넣어 Claude·로컬은 막기(Codex·agy·full access는 여전히 열림).
- **백업·Undo(AIWorkspace backups)**, **디스크 보고**, **chat_storage 도구**: 봉인된 바이트를 그대로 다루면 되지만
  "크기·내용 미리보기"는 복호화 경로 필요.
- **옛 앱**: 봉인된 chats/<id>.json을 못 읽음 → 깨진 파일로 보고 따로 보관할 수 있음. stable 배포 순서 주의.

## 남는 한계 (A를 해도)

- 같은 사용자 권한의 프로그램이 Keychain 창에서 사용자가 "허용"을 누르면 키를 얻는다.
- `.work/`, `rooms/<id>`, CLI 세션은 평문(AI·CLI가 직접 써야 함).
- 앱 실행 중 메모리 덤프는 막지 않음(같은 사용자 디버거 권한은 SIP·hardened runtime 범위).

## 순서 제안 (각 30분 안팎)

1. `EnterpriseSeal`을 AIAccounts로 옮기기(동작 그대로, 테스트 유지).
2. `chats/<id>.json` 봉인 + 옮김 + 키 없음 처리(Enterprise 방만), 테스트.
3. 사이드바·검색 경로 확인(복호화 비용, 제목 색인 결정).
4. 동기화: Enterprise 사본 봉인 또는 동기화 금지(사용자 결정 필요).
5. 세션 파일: 답 뒤 정리 여부(사용자 결정 필요: resume 품질과 맞바꿈).
