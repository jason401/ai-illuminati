# Enterprise 방 기록·세션 격리 — 메모 (2026-12-06)

원칙(사용자): Enterprise 방이 다루는 데이터는 Enterprise가 아닌 AI가 접근하지 못하게.
**사용자 결정 (2026-12-06): 파일 암호화(선택지 A)는 하지 않음.** 로컬 서명 앱의 Keychain 꼬임·복구 비용 대비 실익이 작고, `memory/enterprise.json`과 `chats/` 모두 파일 분리·앱 게이트·`Enterprise.closedReads`(선택지 C)로 유지.

## 지금 상태

- `memory/enterprise.json`: 평문 `0600` JSON으로 분리 저장(iCloud 미동기화, 검토 회의·비서·AI 검색 제외). 이전 `main` 빌드가 `AIIE1\n`으로 봉인해 둔 파일이 있으면 최초 로드 시 1회 복호화해 평문 `0600`으로 되돌리고 구 Keychain 항목을 정리.
- 평문으로 남는 곳: Enterprise 방의 `chats/<id>.json`, `.work/`, `.assets/`, `~/.ai-illuminati/rooms/<id>`(NativeSessions),
  Enterprise 계정 폴더 `~/.ai-illuminati/accounts/<id>/`(Claude `projects/*.jsonl`, Codex `sessions/` 기록).
- `Enterprise.closedReads`가 Claude(Read 금지·sandbox denyRead)와 로컬 셸(Seatbelt)은 막는다.
  **Codex, agy, full access Bash**는 디스크를 그대로 읽는다(full access sandbox 없음은 사용자 결정, 유지).

## 검토했던 선택지

| | A. 앱이 쓰는 파일 봉인 (하지 않음) | B. AI가 못 받는 위치로 옮기기 | C. 파일 분리·접근 규칙 유지 (채택) |
|---|---|---|---|
| 방법 | `memory/enterprise.json`·`chats/<id>.json`을 AES-GCM + 로그인 Keychain 키로 봉인 | Enterprise 기록을 다른 폴더(예: `~/Library/Application Support/AI Illuminati Enterprise/`)로 | `memory/enterprise.json` 분리 + 앱 게이트 + `closedReads` 유지, Codex는 `--sandbox` 읽기 제한이 생기면 적용 |
| 막는 것 | 직접 읽기(단 `.work/`·CLI 세션 제외) | 아무것도 못 막음: 같은 사용자 권한이면 어느 폴더든 읽힘 | 앱 주입·검색·iCloud + Claude·로컬 셸 직접 읽기 |
| 비용 | 로컬 서명 Keychain 팝업/유실 리스크, 복호화 경로·동기화 복잡도 | 경로만 바꿈 | 없음 |

**B는 단독으로는 효과 없음**(macOS는 같은 사용자의 다른 프로세스를 폴더로 구분하지 않음; TCC 보호 폴더는 앱도 같이 못 씀).

## 추후 필요할 때 정할 항목 (암호화 없이도 유효)

- **동기화(DeviceSync, iCloud)**: `includeSchool` 켠 경우에만 Enterprise 방 사본이 iCloud로 감. 원하지 않으면 기본 꺼짐 유지 또는 동기화 제외.
- **Enterprise 계정 CLI 세션 파일**(`accounts/<id>/projects/*.jsonl`, `sessions/`): CLI가 평문으로 씀. 더 줄이고 싶다면 (1) 답이 끝나면 해당 방의 세션 파일을 지우고 resume는 앱 요약으로(이어 말하기 품질↓), (2) 다른 계정 폴더 전체를 `closedReads`에 넣어 Claude·로컬만이라도 차단.
- **남는 한계**: 같은 사용자 권한의 full-access 터미널·Codex·agy는 디스크의 `memory/enterprise.json`, `chats/`, `.work/`, `rooms/<id>`, CLI 세션을 OS 수준에서 막지 않음.
