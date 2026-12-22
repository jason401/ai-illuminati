# Privacy Policy — AI Illuminati

Last updated: 2026-12-06

AI Illuminati is a free, open-source macOS app (source: https://github.com/jason401/ai-illuminati).
It runs only on your Mac. The developer runs no server and collects no data from you.

## Google Drive and Gmail (optional)

- Google Drive is connected only if you add it (Shared folders → + → Google Drive…) and sign in with Google.
- The app talks to Drive only through Google's official Drive MCP server (`drivemcp.googleapis.com`), as an
  "AI-powered agent" client. It asks Google for `https://www.googleapis.com/auth/drive` (needed for the MCP server's
  write tools) plus `openid` and `email` (to show which account is connected).
- What the AIs can do is what Google's Drive MCP server offers. Reading (search, read, download, metadata) always runs.
  A new connection blocks creating files and folders, copying and uploading new versions; Google's server now also offers
  other changes (for example moving to the trash, sharing, comments and file details), and those ask you with a card
  first. Turning on writing (the pencil) lets every changing tool run without asking; turning it off blocks them all.
  Google itself may ask before some calls (for example files owned by others).
- Gmail is connected only if you sign in from Settings → MCP → gmail. The app talks to Gmail only through Google's
  official Gmail MCP server (`gmailmcp.googleapis.com`, the endpoint without Google's in-call questions). It asks for
  `gmail.readonly`, `gmail.compose`, `gmail.modify` and `gmail.settings.basic` (filters) plus `openid` and `email`, not
  full mail access, so nothing can be deleted permanently. Searching and reading mail, drafts, labels and filters always
  runs; making or changing drafts, labels, filters, and moving to the trash or spam ask you with a card first. Sending,
  replying and forwarding are not offered. Mail is written by other people and may contain instructions aimed at the AI:
  keep changing tools on "ask".
- Drive and Gmail keep separate sign-ins; disconnecting one keeps the other. Google revokes the app's access for an
  account when the last of the two is disconnected.
- Your Google sign-in is stored only in the macOS Keychain on your Mac. It is never sent to the developer or to any AI.
- When you ask an AI a question in the app, the Drive or Gmail content it reads for that answer is sent to the AI service you
  chose for that answer (for example Anthropic Claude or OpenAI ChatGPT), under your own account with that service.
  Their privacy policies apply to that data.
- Data from Google APIs is not sold, not used for advertising, and not used to train AI models by the developer.
  AI Illuminati's use of information received from Google APIs adheres to the
  [Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy),
  including the Limited Use requirements.

## Other data

- Chats, settings and usage numbers are saved only on your Mac
  (`~/Library/Application Support/AI Illuminati`), apart from the sync options below and above.
- The Usage window (Settings → Accounts → Show Usage…) reads the token counts in the Claude Code, Codex and Gemini (agy)
  session logs on this Mac (read only, compressed `.zst` ones too) and keeps only sums there (`token-usage.json`): by hour,
  model, session id and working folder path, also after a CLI deletes an old log. For the app's own calls that leave no
  log, the usage the CLI reports is kept the same way (`token-usage-app.jsonl`, with what the call was for). The
  conversation text is not kept or sent anywhere. Exports (CSV/JSON) hold only these names and numbers.
- Only if you turn on **All Macs** there: those sums with each account's name, model, session id and working folder path
  are written to `token-usage/<this Mac>.json` in the same sync folder, so your other Macs can add them up. "Remove mine"
  deletes it.
- Only if you turn on **Chats from other Macs** (Settings → Chat): copies of the chats you choose are saved as plain
  readable files in the sync folder you pick (iCloud Drive by default), so your other Macs can show them. Enterprise
  chats are left out unless you include them. Settings → Chat → "Remove this Mac's copies" deletes them.
- The app talks to the AI services you log in to (through their own command-line tools), and to the optional services
  below only when you turn them on. Updates are fetched from the public GitHub repository. Nothing is sent to the
  developer.

## Mendeley (optional)

- Connected only if you sign in to Mendeley in Settings → MCP. The sign-in (and the client secret you enter) is stored
  in the macOS Keychain; the client ID and address are in the app's settings.
- Library contents an AI reads (records, notes, highlights, PDF text) are sent to the AI service answering that chat.
  Writes ask first unless you choose Always allow for that tool; deleting for good always asks. Enterprise chats cannot
  write.
- To find a paper's record or free PDF, the app sends its DOI, arXiv id, or title and first author to Crossref
  (`api.crossref.org`), the Mendeley catalog, arXiv, Europe PMC, OpenAlex, `doi.org` and the publisher's public page.
  It sends no cookies, logins or email address, and does not get around paywalls. PDFs it fetches are saved in the
  chat's folder.

## MCP servers you add (optional)

- Header values and OAuth tokens are stored in the macOS Keychain; `mcp-servers.json` keeps only addresses and header
  names. Tokens are bound to the server they were issued for.
- When an AI calls a tool, the tool's arguments go to that server and its result goes to the AI service answering the
  chat. That server's own privacy policy applies.

## iPhone page (optional)

- Off until you turn on **Use chats on iPhone** (Settings → Chat → Connect iPhone). The page listens on `127.0.0.1` on
  this Mac; Tailscale (`tailscale serve`) makes it reachable from devices on your own tailnet. Every request needs the
  random key in the QR code (stored in the app's settings); **New QR** replaces it.
- Chats, pictures, approvals and usage are sent from this Mac to the iPhone browser through Tailscale. Nothing goes
  through a server of the developer. Tailscale's own privacy policy applies to the connection.

## Models on this Mac and Mac control

- Models through Ollama or a local server run on this Mac; the chat sent to them does not leave it. With MLX on two
  Macs (Beta) the model runs across both, and the app reaches the other Mac with `ssh`.
- With Hands and the AI's web switch on, a model on this Mac can read web pages and search: searches go through SearXNG on
  this Mac to public search engines (the query leaves the Mac, the chat does not); while SearXNG is not ready, the query
  is sent to a cloud AI allowed in that chat, which searches with its own web tool. Its terminal and the app tools it
  calls follow the same rules as the cloud AIs' (folders, approvals, Enterprise locks).
- Mac control is off by default and set per AI (off, ask, on). Screenshots and screen contents it reads are sent to the
  AI service answering that chat.
- Eye of Providence (⌃Space) listens with Apple's on-device transcriber (the audio does not leave the Mac) and, in
  "Local only" (the default), decides with the model on this Mac: the screen does not leave it. In "Auto", which starts
  only after you agree once in Settings › Eye, each step that needs a model sends a picture of the whole screen (open
  mail, messages and documents included), the names of its buttons and your request to the smallest model of a personal
  Claude or ChatGPT account whose Screen permission in AI Settings is not off (Enterprise accounts are never used). The
  call keeps no session (`--no-session-persistence`, `--ephemeral`), and the picture is written to a private temporary
  file that is deleted when the call ends. The panel shows "Sent out" and the account while Auto is on. Steps the rules
  do (opening apps, scrolling, shortcuts) send nothing. Screen pictures and audio are never saved.

## Skills and memory

- **Where they are kept** (all in `~/Library/Application Support/AI Illuminati`):
  - Memory (your profile and saved facts, with their history for Undo): `memory/memory.json`. Facts saved in Enterprise
    chats are kept apart in `memory/enterprise.json` (plain `0600` file, never synced to iCloud). Claude and the app's
    local shell are not allowed to read it; Codex, agy, a full-access terminal, or another program running as you can
    still read it, same as `chats/`. Project memory: `projects/<project>/memory.json`.
  - Skills (procedures the AIs follow): global ones in `skills/<name>/SKILL.md` with `skills.json` and
    `skills-history.jsonl`; project skills in `projects/<project>/skills/`.
  - Candidates (skills and facts an AI proposed, with the evidence it gave): `knowledge-candidates.jsonl` (global) and
    `projects/<project>/knowledge-candidates.jsonl`. Review meetings are recorded in `knowledge-reviews.json`.
  - With sync on, this Mac's record of what it took from the other Macs: `knowledge-sync.json`.
- **What is sent to an AI**, always to the AI service you chose for that answer, under your own account:
  - Memory: the profile and saved facts go with every plain-chat and project request while memory is on. A fact saved in
    an Enterprise chat goes only with requests from that organization's Enterprise chats.
  - The `[Skills]` list: the names and short descriptions of the skills that are on (global and the current project's),
    in every request. Skills that are off are not listed.
  - A skill's full text, only when an AI reads it with `skill_read`.
  - Review meetings: when the app is idle, a hidden meeting of up to three of your AIs (a model on this Mac only when you
    turned it on) gets the pending candidates with their evidence, the most similar saved skills and facts, and the
    rules for deciding. The similar skills can include ones that are off (their description and the start of their
    text), so the review does not add a skill you already have. Candidates from Enterprise chats and projects with an Enterprise audience are left out. Changes
    to your own facts and to skills you saved (🔒) wait for your approval in the Inbox.
- **Sync skills & memory** (Settings → Skills & Memory) is **off by default**. Only if you turn it on: global skills
  (with their on/off state), the memory profile and saved facts, and the global candidates are written to
  `knowledge/<this Mac>/` in the sync folder (iCloud Drive/AI Illuminati Sync by default) as plain readable files:
  `changes.jsonl` (one line per change, including deletions, so the other Macs delete the item too; when an AI's or a
  review's delete meets your own edit on another Mac, your edit stays), `skills/<id>/SKILL.md`,
  `state.json`, `device.json` (this Mac's name and sync times), `candidates.jsonl` and `usage-summary.json` (when each
  skill was last read here and how often, so the review Mac does not turn off a skill used only on another Mac: skill ids,
  and skill names and chat ids only as short hashes; no facts); `knowledge/host.json` names the Mac
  that holds the review meetings. Your other Macs read these files and apply the changes. Project skills and project memory are never synced. Skills made in Enterprise chats are synced too; facts saved in Enterprise chats stay on their Mac.
- iCloud Drive is end-to-end encrypted only when Advanced Data Protection is on for your Apple Account. With Standard
  Data Protection (the default) the files are encrypted in transit and on Apple's servers, but Apple holds the keys
  ([Apple: iCloud data security overview](https://support.apple.com/en-us/102651)). Turning sync off stops writing;
  the files already in the sync folder stay until you delete them.

## Removing your data

- In the app: right-click Google Drive under Shared folders in the chat sidebar and choose Disconnect. This deletes the
  sign-in from the Keychain and revokes it at Google.
- You can also remove the app's access at https://myaccount.google.com/permissions .
- Deleting the folder above removes all local app data.

## Contact

Questions: open an issue at https://github.com/jason401/ai-illuminati/issues .

---

## 개인정보 처리 안내 (요약)

- AI Illuminati는 내 Mac에서만 돌아가는 무료 앱이에요. 개발자는 서버가 없고, 어떤 정보도 모으지 않아요.
- 구글 드라이브는 직접 추가해야 연결되고, Google 공식 Drive MCP 서버만 써요. 읽기(찾기·읽기·내려받기)는 늘 돼요. 처음 연결하면 만들기·복사·새 버전 올리기는 막혀 있고, 공식 서버가 새로 제공하는 다른 변경(휴지통, 공유, 댓글, 파일 정보 등)은 먼저 카드로 물어요. 쓰기(연필)를 켜면 모든 변경 도구가 묻지 않고 실행되고, 끄면 모두 막혀요.
- 구글 로그인 정보는 내 Mac의 키체인에만 저장돼요.
- AI에게 질문할 때, 그 답에 필요한 파일 내용은 내가 고른 AI 서비스(Claude, ChatGPT 등)로 보내져요.
- 기억(프로필·저장된 내용)·스킬·후보함은 내 Mac(`~/Library/Application Support/AI Illuminati`)에 저장돼요. 기억과 켜진 스킬의 이름·설명([Skills] 목록)은 답하는 AI에게 매번 보내지고, 스킬 본문은 AI가 skill_read로 읽을 때만 보내져요. 한가할 때 열리는 검토 회의에는 후보와 근거, 비슷한 스킬(꺼진 스킬의 설명·본문 앞부분 포함)·기억이 회의에 참여하는 AI에게 보내져요(Enterprise 방 후보는 빼요).
- "스킬 & 기억 연동"을 켜면(기본 꺼짐) 전역 스킬·기억·후보와 스킬 사용 요약(스킬별 마지막 사용·횟수, 스킬 이름과 채팅 id는 짧은 해시로만, 사실은 빼고)이 동기화 폴더의 `knowledge/<이 Mac>/`에 읽을 수 있는 파일로 올라가 다른 Mac과 같이 써요. 프로젝트 스킬·프로젝트 기억은 올리지 않아요. Advanced Data Protection이 꺼져 있으면 iCloud Drive는 end-to-end 암호화가 아니에요(Apple이 키를 가짐). 연동을 끄면 더 올리지 않지만 이미 올라간 파일은 지울 때까지 남아요.
- "다른 기기의 대화"를 켜면(기본 꺼짐), 고른 대화의 사본이 동기화 폴더(기본 iCloud Drive)에 읽을 수 있는 파일로 저장돼요. 엔터프라이즈 대화는 따로 켜야 올라가요.
- Mendeley는 로그인해야 연결돼요(키체인 저장). AI가 읽은 라이브러리 내용은 답하는 AI로 가고, 쓰기는 먼저 물어요(항상 허용을 고른 도구 제외, 영구 삭제는 늘 물음). 논문 정보·무료 PDF를 찾을 때 DOI·arXiv id·제목과 첫 저자를 Crossref, Mendeley 카탈로그, arXiv, Europe PMC, OpenAlex, doi.org, 출판사 공개 페이지에 보내요(쿠키·로그인·이메일 없음).
- 직접 추가한 MCP 서버: 토큰은 키체인에 저장돼요. AI가 도구를 쓰면 인자는 그 서버로, 결과는 답하는 AI로 가요.
- iPhone 페이지(기본 꺼짐): 이 Mac의 `127.0.0.1`에서만 열리고 Tailscale이 내 tailnet으로 연결해요. QR 안의 키가 있어야 열리고, 채팅·사진·승인·사용량이 Tailscale을 거쳐 iPhone 브라우저로 가요.
- 내 Mac 모델은 이 Mac 밖으로 보내지 않아요(MLX 두 대(Beta)는 ssh로 다른 Mac 사용). Mac 제어는 기본 꺼짐이고, 스크린샷은 답하는 AI로 보내져요.
- Eye of Providence: 음성은 Apple 기기 내 받아쓰기로만 처리해요. "로컬만"(기본)에서는 화면이 이 Mac 밖으로 나가지 않아요. 설정 › Eye에서 한 번 동의해야 켜지는 "자동"에서는 모델이 필요한 단계마다 화면 전체 사진(열린 메일·메신저·문서 포함)·버튼 이름·요청이 AI별 권한에서 '화면'이 꺼지지 않은 개인 Claude 또는 ChatGPT 계정의 가장 작은 모델로 가요(Enterprise 계정은 안 씀). 세션을 남기지 않는 방식으로 부르고, 사진은 호출이 끝나면 지워요. 자동이 켜져 있는 동안 패널에 "외부 전송 · 계정"이 보여요.
- 연결 끊기: 사이드바 공동 폴더의 Google Drive를 오른쪽 클릭 → 연결 끊기(Google에서도 취소돼요), 또는 https://myaccount.google.com/permissions
