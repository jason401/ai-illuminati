import Foundation
import AILocalization

// The one page the iPhone opens, drawn like the Mac's chat window: the list like its sidebar (search, new chat,
// projects that fold), and a chat that slides in from the right with the Mac's look (my message in a gray bubble on the
// right, answers full width under the AI's colored name, the rounded message box). A chat is `#c=<id>` and a new one
// `#new[=<project>]`, so Back and a swipe to the right (the page follows the finger) return to the list, which keeps
// its place. Only changed messages are redrawn. It polls the App's /api/ while visible.
public enum RemotePage {
    public static func html() -> Data {
        let strings: [String: String] = [
            "reply": L("답장", "Reply"), "replyPart": L("이 부분에 답장", "Reply to selection"),
            "replyTo": L("{name}에게 답장", "Reply to {name}"), "replyCancel": L("답장 취소", "Cancel reply"),
            "replyBack": L("답장으로 돌아가기", "Back to reply"), "replyMore": L("외 {n}개", "{n} more"),
            "replyLimit": L("800자 이내로 다시 선택해 주세요.", "Select up to 800 characters."),
            "stopStep": L("이 단계의 에이전트를 멈출까요?", "Stop this step’s agent?"),
            "stepRunning": L("진행 중", "running"), "childChats": L("하위 채팅", "Child chats"),
            "olderChats": L("이전 대화 보기", "Show older chats"),
            "stepReport": L("결과 보고", "Report"), "stepReadOnly": L("단계 채팅 · 읽기 전용", "Step chat · read only"),
            "list": L("목록", "Chats"), "empty": L("채팅이 없어요.", "No chats."),
            "noKey": L("Mac의 'iPhone 연결' 창에서 QR을 다시 찍어 주세요.", "Scan the QR again in 'Connect iPhone' on the Mac."),
            "offline": L("Mac에 연결할 수 없어요.", "Cannot reach the Mac."), "working": L("답변 중", "Answering"), "answering": L("답변 중…", "Responding…"),
            "allow": L("허용", "Allow"), "deny": L("거절", "Deny"), "message": L("메시지를 입력하세요…", "Write a message…"),
            "askAnything": L("무엇이든 물어보세요", "How can I help you today?"), "failed": L("보내지 못했어요", "Could not send"),
            "opinionSummary": L("의견 정리", "summary of the views"), "opinionFailed": L("실패", "failed"), "opinionMissing": L("답변이 없어요.", "No answer available."),
            "opinionClose": L("닫기", "Close"), "details": L("자세히", "Details"), "inbox": L("알림함", "Inbox"), "review": L("검토", "Review"), "answerIt": L("답하기", "Answer"),
            "openChat": L("채팅 열기 ›", "Open chat ›"), "moreActions": L("더 보기", "More"), "rename": L("이름", "Rename"), "renameFull": L("이름 바꾸기", "Rename"),
            "pin": L("고정", "Pin"), "unpin": L("고정 해제", "Unpin"), "delete": L("삭제", "Delete"),
            "deleteAsk": L("‘{t}’를 영구 삭제할까요?\n질문·답·대화 요약과 이 방이 만든 세션 기록·작업 파일이 함께 지워져요. 되돌릴 수 없어요.",
                           "Permanently delete “{t}”?\nIts messages, answers and summary, and the sessions and work files it made, are deleted too. This cannot be undone."),
            "assistant": L("비서", "Assistant"), "assistantYou": L("나", "You"), "assistantOff": L("Mac 설정에서 비서를 켜 줘.", "Turn on the assistant in Mac Settings."),
            "assistantSetup": L("담당 Mac에서 이름과 말투를 먼저 정해 줘.", "Choose a name and style on the host Mac."), "assistantHost": L("담당 Mac에 연결", "Connect to the host Mac"),
            "assistantApprove": L("승인하고 시작", "Approve and start"), "assistantDecline": L("거절", "Decline"), "assistantOutside": L("외부 입력", "Outside input"),
            "assistantForget": L("잊기", "Forget"), "assistantForgotten": L("잊은 메시지", "Forgotten message"), "assistantRule": L("규칙에 추가", "Add rule"),
            "assistantWork": L("작업 채팅 열기", "Open work chat"), "assistantUndo": L("되돌리기", "Undo"), "assistantUndone": L("되돌림", "undone"),
            "assistantWebCounts": L("검색 {search} · 읽음 {fetch}", "Searches {search} · Reads {fetch}"), "assistantWebSkipped": L("못 연 링크 {n}개", "Links not opened ({n})"),
            "assistantWebResearching": L("조사 중", "Researching"), "assistantGoalRemoved": L("goal에서 {n}곳 뺌", "{n} removed from the goal"),
            "assistantApply": L("적용", "Apply"), "assistantCancel": L("취소", "Cancel"), "assistantReadOnly": L("읽기만 승인", "Approve read-only"),
            "assistantAsWork": L("작업으로 승인", "Approve as work"), "assistantBoard": L("상황판", "Board"), "assistantAgain": L("그래도 되돌릴까?", "Undo anyway?"),
            "assistantNext": L("다음", "Next"), "assistantBrief": L("브리핑", "Briefing"), "assistantMore": L("더 보기", "More"), "assistantToday": L("오늘", "Today"),
            "assistantYesterday": L("어제", "Yesterday"), "assistantRuleTag": L("규칙 제안", "Suggested rule"), "assistantActivity": L("활동", "Activity"),
            "assistantHow": L("어떻게 했는지", "How it did this"),
            "act_user": L("내가 물어봄", "You asked"), "act_brief": L("아침 정기", "Morning"), "act_evening": L("저녁 정기", "Evening"),
            "act_night": L("밤 정기", "Night"), "act_wake": L("스스로 깨움", "Own wake"), "act_mail": L("새 메일", "New mail"),
            "act_todo": L("작업 끝남", "Job finished"), "act_calendar": L("일정 변경", "Calendar change"), "act_change": L("변화 감지", "Change found"),
            "act_quota": L("쿼터 리셋 전", "Before quota reset"), "act_digest": L("메일·캘린더 확인", "Mail and calendar check"),
            "act_o_answered": L("대답", "Answered"), "act_o_brief": L("브리핑", "Brief"), "act_o_quiet": L("조용히 끝남", "Ended quietly"),
            "act_o_failed": L("실패", "Failed"), "act_o_digest": L("확인", "Checked"), "act_running": L("진행 중", "Running"), "act_stopped": L("중단됨", "Interrupted"),
            "act_all": L("전체", "All"), "act_lane": L("말 건 것", "Spoke"), "act_quiet": L("조용히 끝남", "Quiet"), "act_failed": L("실패", "Failed"),
            "act_hide": L("메일·캘린더 확인 숨기기 ({n}개)", "Hide mail and calendar checks ({n})"),
            "act_flips": L("⚠ 판단 바뀜 {n}번: 같은 주제를 다르게 저장함", "⚠ Changed its mind {n} times on one subject"), "act_empty": L("이 날 기록이 없어.", "Nothing recorded this day."),
            "act_notOwner": L("기록은 담당 Mac에 있어. 그 Mac에 연결해서 봐 줘.", "The record is on the host Mac. Connect to it to see it."),
            "act_off": L("활동 기록이 꺼져 있어 (Mac 비서 설정).", "The activity log is off (Mac assistant settings)."),
            "act_woke": L("깨어난 이유", "Why it woke"), "act_read": L("읽은 것", "What it read"), "act_tools": L("쓴 도구", "Tools used"),
            "act_result": L("결과", "Result"), "act_input": L("넣은 값", "Input"), "act_output": L("결과", "Result"), "act_none": L("없음", "None"),
            "act_judge": L("도구 없이 판단만 함", "No tools: judgment only"),
            "act_silent": L("나한테 말 안 함", "Did not message you"), "act_unsent": L("비서가 쓴 답 (안 보냄)", "What it wrote (not sent)"),
            "act_quietWord": L("할 말 없음(QUIET)으로 끝냄", "Ended with nothing to say (QUIET)"),
            "act_interrupted": L("앱이나 비서가 멈춰 끝을 기록하지 못했어.", "The app or the assistant stopped before the end was recorded."),
            "act_noFacts": L("저장한 사실 없음", "No facts saved"), "act_left": L("남긴 것", "Left behind"), "act_seeAnswer": L("대화에서 이 답 보기 ›", "See this answer in the lane ›"),
            "act_fold": L("백그라운드 작업 {n}개", "{n} background tasks"), "act_checks": L("확인 {n}", "{n} checks"),
            "act_outside": L("⚠ 외부 입력", "⚠ Outside input"), "act_outside_read": L("외부 글 읽음", "Read outside writing"), "act_attempt": L("먼저 실패: ", "Failed first: "),
            "act_toolN": L("도구 {n}", "{n} tools"), "act_refused": L("거절 {n}", "{n} refused"),
            "act_sec": L("초", " s"), "act_min": L("분", " min"), "act_more": L("펼치기 ({n})", "More ({n})"),
            "act_where": L("기록은 비서가 돈 Mac에 있어 · 읽기 전용", "Kept on the Mac that ran it · read only"),
            "act_came": L("받은 내용", "What came in"), "act_nothing": L("할 말 없음", "nothing to say"), "act_wrote": L("내가 쓴 말", "What you wrote"),
            "assistant_proposed": L("승인 대기", "Needs approval"), "assistant_approved": L("승인됨", "Approved"), "assistant_rejected": L("거절됨", "Declined"),
            "assistant_started": L("진행 중", "Running"), "assistant_done": L("완료", "Done"), "assistant_failed": L("실패", "Failed"), "assistant_chat": L("채팅", "Chat"),
            "assistant_todo": "TODO", "assistant_calendar": L("캘린더", "Calendar"), "assistant_notion": "Notion", "assistant_settings": L("설정 변경", "Settings"),
            "assistant_tool": L("도구 실행 확인", "Tool call"), "assistant_access": L("도구 권한 요청", "Tool access"), "assistantOnce": L("이번 1번", "This once"),
            "assistantTodayOnly": L("오늘만", "Today only"), "assistantAlways": L("항상 (모든 방)", "Always (every chat)"),
            "assistantGrants": L("비서가 받은 허락", "Allowed for the assistant"), "assistantGrantCancel": L("취소", "Cancel"), "assistantRoutines": L("루틴", "Routines"),
            "assistantEngines": L("엔진", "Engines"), "engineOn": L("연결됨 · 남은 {n}%", "Connected · {n}% left"),
            "engineBelow": L("남은 {n}% · 하한 아래", "{n}% left · under the floor"), "engineLogin": L("로그인 필요 (Mac에서)", "Sign-in needed (on the Mac)"),
            "engineChecking": L("확인 중…", "Checking…"), "engineOff": L("안 씀", "Not used"), "engineUp": L("위로", "Up"), "engineDown": L("아래로", "Down"),
            "engineFloor": L("엔진마다 남겨 둘 사용량 {n}%", "Each engine keeps {n}%"),
            "engineNote": L("위에서부터 차례로 써. 로그인이 풀렸거나 한도에 걸리면 다음 엔진이 바로 이어받아.", "Tried top to bottom; a signed-out or used-up engine hands the turn to the next at once."),
            "assistantAlwaysOn": L("항상 켜짐", "Always on"), "assistant_opinion": L("읽기 전용", "read-only"), "assistant_work": L("작업", "work"),
            "unreadFailed": L("작업 실패", "Failed"), "newChat": L("새 대화", "New chat"), "newIn": L("이 프로젝트에 새 대화", "New chat in this project"),
            "showMore": L("더 보기 ({n})", "Show more ({n})"), "showLess": L("접기", "Show less"),
            "search": L("대화 검색", "Search chats"), "cancel": L("취소", "Cancel"), "results": L("검색 결과", "Results"), "noResults": L("찾은 대화가 없어요", "No chats found"),
            "copy": L("복사", "Copy"), "copied": L("복사됨", "Copied"), "copyFailed": L("복사 안 됨", "Not copied"), "share": L("공유", "Share"),
            "expand": L("펼치기 · {n}줄", "Show all · {n} lines"), "fold": L("접기", "Fold"), "textBlock": L("텍스트", "Text"), "codeBlock": L("코드", "Code"),
            "fileReadOnly": L("읽기 전용", "Read only"), "fileClose": L("닫기", "Close"), "fileOnMac": L("이 파일은 Mac에서 확인해 주세요.", "Please check this file on the Mac."),
            "fileGone": L("파일을 볼 수 없어요.", "The file cannot be shown."), "filePage": L("{n}쪽", "Page {n}"), "fileCut": L("파일이 커서 앞부분만 보여요.", "A large file: only its beginning is shown."),
            "noPicture": L("그림을 못 띄웠어요: ", "Could not show the picture: "), "reloadPicture": L("그림 다시 불러오기", "Load picture again"),
            "reloading": L("불러오는 중…", "Loading…"), "savePicture": L("저장", "Save"), "tapRetry": L("탭해서 다시 받기", "Tap to load again"),
            "readOnly": L("회의 기록 · 읽기 전용", "Meeting record · read only"), "queued": L("대기 중", "Waiting"), "stop": L("멈추기", "Stop"),
            "stopping": L("멈추는 중…", "Stopping…"), "sendNow": L("지금 보내기", "Send now"), "stopSendNow": L("멈추고 지금 보내기", "Stop and send now"),
            "queuedCount": L("대기 {n}개", "{n} waiting"), "justStarted": L("· 방금 시작", "· just started"), "minutes": L("· {n}분째", "· {n} min"),
            "toBottom": L("맨 아래로", "Scroll to bottom"),
            "photo": L("사진", "Photo"), "dropPhoto": L("놓으면 사진 추가", "Drop to add photos"),
            "assistantPhotos": L("비서에게는 사진을 한 번에 4장까지 보낼 수 있어요", "Up to 4 photos at a time to the assistant"),
            "dropAnywhere": L("어디에 놓아도 돼요 · 보내기 전에 볼 수 있어요", "Anywhere · you check them before sending"),
            "dropReadOnly": L("읽기 전용 대화라 사진을 넣을 수 없어요", "This chat is read only: no photos"),
            "send": L("보내기", "Send"), "pickOnce": L("이 메시지에만 적용돼요", "For this message only"), "drawRow": L("그림 그리기", "Draw a picture"),
            "drawHint": L("이 Mac의 그림 모델이 그대로 그려요", "This Mac's picture model draws it as typed"), "drawShape": L("비율", "Shape"), "drawDefault": L("기본 ", "Default "),
            "drawAgain": L("방금 그림 이어서", "Like the last picture"), "drawFrom": L("마지막 사진·그림을 원본으로", "Start from the latest picture"),
            "drawReading": L("지금 읽은 설정: ", "Reading: "),
            "drawNote": L("누르면 맨 끝에 넣기 · 이 그림에만 적용 · /draw help", "Tap to add at the end · for this picture only · /draw help"),
            "drawFill": L("누르면 이름 채우기", "Tap to fill the name"), "drawFold": L("접기", "Fold"), "drawOpen": L("펼치기", "Show"), "drawClose": L("닫기", "Close"),
            "auto": L("자동", "Auto"), "autoAccount": L("자동 (남은 사용량 기준)", "Automatic (most usage left)"),
            "autoModel": L("자동 (Settings의 AI별 설정)", "Automatic (Settings by AI)"), "autoEffort": L("자동 (일에 맞게)", "Automatic (by the work)"),
            "accountNote": L("고르면 이 대화에 저장돼요 · 여러 명 체크는 Mac에서", "Saved in this chat · check several on the Mac"),
            "modelNote": L("{name}의 모델 · 계정을 바꾸면 자동으로", "{name}'s models · back to Auto when the account changes"), "refreshModels": L("지금 새로고침", "Refresh now"),
            "effortNote": L("이 모델이 받는 thinking 단계", "Thinking levels this model takes"),
            "chipAccount": L("답할 AI", "Who answers"), "chipModel": L("모델", "Model"), "chipEffort": L("thinking", "Thinking"), "dismiss": L("빼기", "Remove"),
            "mine": L("메인방이 맡는 일: ", "The main room's part: "), "parked": L("⏸ 보류됨 · 답하면 다시 진행", "⏸ Parked · answer to go on"),
            "recommended": L(" (추천)", " (recommended)"), "result": L("결과 보기", "Show the result"), "assumed": L("가정: ", "Assumed: "),
            "dismissed": L("요청을 알림함에서 뺐어요", "Removed from the inbox"), "undo": L("되돌리기", "Undo"),
            "notes": L("메모", "Notes"), "projectInfo": L("프로젝트 정보", "Project info"),
            "infoViewOnly": L("iPhone에서는 보기만 해요 · 바꾸려면 Mac의 프로젝트 정보에서", "View only here · change it in Project info on the Mac"),
            "infoSummary": L("대화 {chats}개 · 남은 할 일 {todos}개", "{chats} chats · {todos} TODOs left"), "infoGit": L("Git 저장소", "Git repository"),
            "infoDocs": L("문서 폴더 (Git 없음)", "Documents folder (no Git)"),
            "infoDocsHint": L("글·그림·슬라이드를 함께 다루는 문서 프로젝트예요. AI가 답할 때마다 이 폴더를 먼저 백업해서 되돌릴 수 있어요 (클라우드에만 있는 파일은 빼고).",
                              "A documents project for text, figures and slides together. The folder is backed up before each answer so it can be undone (not files only in the cloud)."),
            "infoWorktree": L("워크트리", "Worktree"), "infoRules": L("AI 작업 규칙", "Rules for the AIs"),
            "infoRulesNone": L("프로젝트 폴더에 AGENTS.md나 CLAUDE.md를 두면 AI가 답할 때마다 읽어요.", "Put an AGENTS.md or CLAUDE.md in the project folder and the AIs read it with every answer."),
            "infoRulesHint": L("AI가 이 프로젝트에서 답할 때마다 읽는 파일이에요.", "The AIs read these with every answer in this project."),
            "infoFolders": L("폴더·파일", "Folders and files"),
            "infoFoldersHint": L("이 프로젝트의 모든 대화와 TODO에서 AI가 읽는 폴더와 파일이에요.", "Every chat and TODO of this project reads these folders and files."),
            "infoFoldersWork": L("★ 작업 폴더에서 일하고, 나머지는 폴더마다 읽기·수정이 정해져 있어요.", "The project works in the ★ work folder; the others are read or edited as set per folder."),
            "infoWorkFolder": L("작업 폴더", "Work folder"), "infoMissing": L("없음", "Missing"), "infoReadEdit": L("읽기·수정", "Read · edit"),
            "infoReadOnly": L("읽기만", "Read only"), "infoOff": L("읽기 끔", "Not read"), "infoNone": L("아직 없어요", "None yet"), "infoLinks": L("링크", "Links"),
            "infoMemory": L("프로젝트 기억", "Project memory"),
            "infoMemoryHint": L("이 프로젝트의 AI들이 함께 읽고 쓰는 메모 중 사용 중인 개수예요. 내용은 Mac에서 봐요.", "How many notes every AI of this project reads and writes are in use. Read them on the Mac."),
            "memDecision": L("결정·사실", "Decisions and facts"), "memProgress": L("진행 중", "Open progress"), "memLog": L("작업 기록", "Work log"),
            "memArchived": L("보관함 {n}개", "Archive: {n}"), "memNone": L("아직 메모가 없어요", "No notes yet"), "infoChatOnly": L("대화에만 연결된 자료", "Linked to one chat only"),
            "infoChatOnlyHint": L("이 프로젝트의 어떤 대화에만 붙어 있는 폴더·파일이에요.", "These are linked to a chat of this project only."), "infoLock": L("잠금", "Lock"),
            "lockPersonal": L("개인 프로젝트예요. 개인 계정과 내 Mac 모델만 써요.", "A personal project: only personal accounts and models on this Mac."),
            "lockEnterprise": L("{name} Enterprise 프로젝트예요. {name} 계정과 내 Mac 모델만 써요.", "A {name} Enterprise project: only {name} accounts and models on this Mac."),
            "lockLeft": L("아직 안 잠긴 대화 {chats}개 · TODO 목록 {lists}개", "Not locked yet: {chats} chats · {lists} TODO lists"), "infoTodos": L("남은 할 일", "TODOs left"),
            "todosNone": L("남은 할 일이 없어요", "No TODOs left"), "todosYours": L("내 차례", "Your turn"), "notesDone": L("완료", "Done"),
            "notesEmpty": L("아직 노트가 없어요. + 로 만들거나 AI에게 \"노트에 저장해줘\"라고 해 보세요.", "No notes yet. Make one with +, or ask the AI to \"save it to a note\"."),
            "notesHint": L("나와 AI가 함께 써요 · 파란 줄은 AI가 쓴 부분 · Mac의 노트와 같아요", "You and the AIs write here · blue lines are an AI's · the same as on the Mac"), "notesSaving": L("저장 중…", "Saving…"),
            "notesBack": L("노트", "Notes"), "noteNew": L("새 노트", "New note"), "noteEdit": L("편집", "Edit"), "noteView": L("다 썼어요", "Done writing"),
            "noteDone": L("완료 표시", "Mark done"), "noteUndone": L("완료 해제", "Not done"), "notePin": L("핀", "Pinned"), "noteUndo": L("되돌리기", "Undo"),
            "noteHistory": L("변경 기록", "History"), "noteMe": L("나", "Me"), "noteJust": L("방금", "just now"), "noteMin": L("{n}분 전", "{n} min ago"),
            "noteLast": L("마지막 수정: ", "Last change: "), "noteTitleHint": L("제목", "Title"), "noteText": L("노트 내용", "Note text"),
            "notesSaved": L("저장됨", "Saved"), "notesFailed": L("저장하지 못했어요", "Could not save"),
            "usage": L("AI 사용량", "AI Usage"), "usageClose": L("닫기", "Close"), "usageRefresh": L("새로고침", "Refresh"), "usageLoading": L("사용량 확인 중…", "Loading usage…"),
            "usageChecking": L("확인 중…", "Checking…"), "usageRefreshing": L("새 측정값을 기다리는 중…", "Waiting for new readings…"),
            "usageWaiting": L("아직 새 측정값이 없어요. 자동으로 다시 확인해요.", "No new readings yet. The panel will check again automatically."),
            "usageThrottled": L("최근에 새로고침을 요청했어요. 잠시 후 다시 눌러 주세요.", "Refresh was requested recently. Try again in a moment."),
            "usageEmpty": L("표시할 계정이 없어요.", "No accounts to show."), "usageNoReading": L("{device} 기준 · 측정 기록 없음", "{device} · No readings yet"),
            "usageAge": L("{device} 기준 · {n}분 전 측정", "{device} · Measured {n} min ago"), "usageRecent": L("{device} 기준 · 방금 측정", "{device} · Measured just now"),
            "usageFive": L("5시간", "5h"), "usageWeek": L("주간", "Week"), "usageAccountCol": L("계정", "Account"),
            "usageDetailLine": L("{label}: {n}% 남음 · {time}", "{label}: {n}% left · {time}"), "usageSoon": L("곧", "now"), "usageLogin": L("로그인 필요", "Sign-in required"),
            "usageUnused": L("아직 안 씀", "Not used yet"), "usageRefilled": L("충전됨", "Refilled"), "usageRefills": L("{time} 후 충전", "Refills in {time}"),
            "usageDays": L("{n}일", "{n}d"), "usageHours": L("{n}시간", "{n}h"), "usageMinutes": L("{n}분", "{n}m"),
            "perm": L("권한", "Permissions"), "permLive": L("지금 카드 없이 실행 중", "Now running without cards"), "permOff": L("끄기", "Off"),
            "permAuto": L("자동 승인", "Auto-approval"), "permLength": L("기간", "Length"), "permScope": L("범위", "Scope"),
            "permWait": L("대기", "Wait"), "permRecent": L("최근 자동 승인", "Recent auto-approvals"),
            "permAI": L("AI별 설정", "Settings by AI"), "permLocked": L("잠김", "Locked"), "permMac": L("macOS 권한", "macOS permissions"),
            "permMacNote": L("Mac의 시스템 설정에서 바꿀 수 있어요.", "Change these permissions in System Settings on the Mac."), "permUnknown": L("확인 불가", "Unknown"),
            "permOn": L("켜기", "Turn on"), "permView": L("보기 전용", "View only"),
            "permPair": L("이 iPhone으로 바꾸기", "Use this iPhone"), "permCode": L("Mac의 iPhone 창에 이 숫자를 입력해 주세요.", "Type this number in the Mac's iPhone window."),
            "permExpires": L("{n}분 동안 유효해요.", "Valid for {n} minutes."), "permExpired": L("번호가 만료됐어요. 다시 시도해 주세요.", "The code expired. Try again."),
            "permUnpair": L("이 iPhone 연결 해제", "Unpair this iPhone"), "permUnpairAsk": L("이 iPhone에서 권한 변경을 중단할까요?", "Stop allowing this iPhone to change permissions?"),
            "permStale": L("Mac에서 권한이 바뀌었어요. 다시 확인해 주세요.", "Permissions changed on the Mac. Review them and try again."),
            "permFailed": L("권한을 변경하지 못했어요.", "Could not change permissions."),
            "update": L("업데이트", "Update"), "updCurrent": L("이 Mac의 버전", "This Mac's version"), "updAvailable": L("업데이트 있음 {a} → {b}", "Update available {a} → {b}"),
            "updInstall": L("지금 업데이트", "Update Now"), "updCheck": L("업데이트 확인", "Check for Updates"),
            "updConfirm": L("새 버전을 시험·빌드한 뒤 앱이 재시작돼요. 재시작하는 1~2분 동안 연결이 끊겨요. 실행 중인 작업 {n}개가 끝난 뒤 교체돼요. 업데이트할까요?",
                            "The new version is tested and built, then the app restarts; the page is cut off for 1–2 minutes meanwhile. It is replaced after the {n} running tasks finish. Update now?"),
            "updWaitWork": L("실행 중인 작업 {n}개가 끝나면 교체돼요", "Replaced once the {n} running tasks finish"),
            "updRestarting": L("재시작 중… 다시 연결하는 중", "Restarting… reconnecting"),
            "updLost": L("5분 동안 다시 연결되지 않았어요. 업데이트가 실패해 이전 버전으로 되돌아갔거나 Mac이 응답하지 않을 수 있어요. 계속 다시 연결해 볼게요.",
                         "Not back after 5 minutes. The update may have failed and gone back to the previous version, or the Mac is not answering. Still trying to reconnect."),
            "updConfirming": L("새 버전이 켜졌어요 · 설치 확정을 기다리는 중…", "The new version is up · waiting for the install to be confirmed…"),
            "updDone": L("업데이트 완료 · {r}", "Updated · {r}"),
            "updRolledBack": L("새 버전이 제대로 켜지지 않아 이전 버전으로 돌아왔어요.", "The new version did not start properly; the previous version is back."),
            "updFailed": L("업데이트 실패", "Update failed"), "updLast": L("마지막 설치", "Last install"), "res-installed": L("성공", "Succeeded"),
            "res-rolled-back": L("롤백됨", "Rolled back"), "res-failed": L("실패", "Failed"), "updRemote": L("원격", "remote"),
        ]
        let json = String(data: (try? JSONSerialization.data(withJSONObject: strings)) ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
        return Data(template.replacingOccurrences(of: "__STRINGS__", with: json)
            .replacingOccurrences(of: "__LANG__", with: L("ko", "en"))
            .replacingOccurrences(of: "<!--__PUSHHEAD__-->", with: RemotePush.pageHead() + RemoteGoal.pageHead() + RemoteOrders.pageHead())
            .replacingOccurrences(of: "//__PUSH__", with: RemotePush.pageScript() + RemoteGoal.pageScript() + RemoteOrders.pageScript()).utf8)
    }

    static let template = #"""
<!doctype html>
<html lang="__LANG__">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover, interactive-widget=resizes-content">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-status-bar-style" content="default">
<meta name="apple-mobile-web-app-title" content="AI Illuminati">
<meta name="color-scheme" content="light dark">
<link rel="apple-touch-icon" href="/apple-touch-icon.png">
<!--__PUSHHEAD__-->
<title>AI Illuminati</title>
<style>
/* The Mac window's colors: a white chat, a light gray sidebar, the secondary gray, primary washes for bubbles and rows. */
:root { --bg:#fff; --side:#f5f5f6; --text:#1d1d1f; --dim:#86868b; --line:rgba(0,0,0,.1); --fill:rgba(0,0,0,.065); --press:rgba(0,0,0,.08);
  --box:#fff; --accent:#007aff; --warn:#e8870e; --red:#e5483d; --shade:.14; --bar:rgba(255,255,255,.78); --sidebar:rgba(245,245,246,.8); }
@media (prefers-color-scheme: dark) { :root { --bg:#1e1e1e; --side:#232325; --text:#ececec; --dim:#98989d; --line:rgba(255,255,255,.12);
  --fill:rgba(255,255,255,.085); --press:rgba(255,255,255,.1); --box:#2a2a2c; --accent:#0a84ff; --warn:#ff9f0a; --red:#ff6b60; --shade:.35;
  --bar:rgba(30,30,30,.78); --sidebar:rgba(35,35,37,.8); } } * { box-sizing:border-box; -webkit-tap-highlight-color:transparent; }
html, body { margin:0; height:100%; overflow:hidden; background:var(--side); color:var(--text); font:16px -apple-system, system-ui, sans-serif;
  -webkit-text-size-adjust:100%; } button { font:inherit; color:inherit; } svg { display:block; } .hidden { display:none !important; }

/* Two screens side by side: the chat slides over the list, which moves a little left under a shade (like iOS). */
.view { position:fixed; inset:0; display:flex; flex-direction:column; will-change:transform; transition:transform .38s cubic-bezier(.32,.72,0,1); }
#listView { background:var(--side); } #chatView { background:var(--bg); transform:translateX(calc(100% + 30px)); z-index:2; box-shadow:-6px 0 24px rgba(0,0,0,.14); }
#shade { position:fixed; inset:0; background:#000; opacity:0; pointer-events:none; z-index:1; transition:opacity .38s cubic-bezier(.32,.72,0,1); }
body.open #chatView { transform:none; } body.open #listView { transform:translateX(-30%); } body.open #shade { opacity:var(--shade); }
body.instant .view, body.instant #shade, body.dragging .view, body.dragging #shade { transition:none !important; }
@media (prefers-reduced-motion: reduce) { .view, #shade { transition-duration:.01s; } }

/* Bars float over their scroll view, blurred, with a hairline once the content runs under them. */
.bar { position:absolute; left:0; right:0; top:0; z-index:3; padding:env(safe-area-inset-top) 6px 0; height:calc(env(safe-area-inset-top) + 48px);
  display:flex; align-items:center; gap:4px; -webkit-backdrop-filter:saturate(1.8) blur(20px); backdrop-filter:saturate(1.8) blur(20px);
  border-bottom:0.5px solid transparent; transition:border-color .2s; } #listView .bar { background:var(--sidebar); } #chatView .bar { background:var(--bar); }
.bar.under { border-bottom-color:var(--line); } .bar .mid { position:absolute; left:84px; right:84px; text-align:center; pointer-events:none; overflow:hidden; }
.bar .mid b { display:block; font-size:16px; font-weight:600; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
.bar .mid small { display:block; font-size:12px; color:var(--dim); white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
/* The list's bar: this Mac's nickname in the middle, between the tools; once the list runs under it, the title above it. */
#listTitle { left:106px; width:calc(100% - 212px); height:44px; padding:0; pointer-events:auto; background:none; border:0; border-radius:12px; }
#listTitle:active { background:var(--press); } #listTitle .mac:not(:empty)::after { content:''; display:inline-block; width:5px; height:5px; margin:0 2px 3px 6px;
  border:solid currentColor; border-width:0 1.5px 1.5px 0; transform:rotate(-45deg); }
#listTitle b { display:none; } #listView .bar.under #listTitle b { display:block; }
#listTitle .mac { font-size:15px; font-weight:600; } #listView .bar.under #listTitle .mac { font-size:12px; font-weight:400; }
#listTitle .mac:not(:empty)::before { content:''; display:inline-block; width:16px; height:12px; margin-right:5px; vertical-align:-1px; background:currentColor;
  -webkit-mask:url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 18'%3E%3Crect x='3.5' y='1' width='17' height='12' rx='2' fill='none' stroke='black' stroke-width='2'/%3E%3Cpath d='M1 16.5h22' stroke='black' stroke-width='2' stroke-linecap='round'/%3E%3C/svg%3E") center/contain no-repeat; }
.tool { width:44px; height:44px; border:0; background:none; color:var(--accent); display:flex; align-items:center; justify-content:center; border-radius:22px; }
.tool:active { background:var(--press); }
.back { border:0; background:none; color:var(--accent); display:flex; align-items:center; gap:2px; height:44px; padding:0 8px 0 4px; font-size:17px; }
.spacer { flex:1; } .scroll { flex:1; overflow-y:auto; -webkit-overflow-scrolling:touch; overscroll-behavior-y:contain; }
/* Room under the bar as a spacer, not padding: WebKit measures sticky tops from inside the padding, which put code-card heads
   a bar's height too low. */
.scroll::before { content:''; display:block; height:calc(env(safe-area-inset-top) + 48px); }

/* The list, like the Mac sidebar: a big title, the search field, small section names, flat rows with rounded presses. */
#list { padding:0 10px calc(env(safe-area-inset-bottom) + 24px); } h1 { font-size:30px; font-weight:700; margin:4px 12px 10px; letter-spacing:-.3px; }
.searchbox { display:flex; align-items:center; gap:8px; margin:0 10px 6px; }
.field { flex:1; display:flex; align-items:center; gap:7px; height:38px; padding:0 10px; border-radius:10px; background:var(--fill); color:var(--dim); }
.field input { flex:1; min-width:0; border:0; outline:0; background:none; color:var(--text); font:16px -apple-system, system-ui; }
.field input::placeholder { color:var(--dim); } .field .clear { border:0; background:none; color:var(--dim); padding:4px; }
.cancel { border:0; background:none; color:var(--accent); font-size:16px; padding:6px 2px; }
.section { color:var(--dim); font-size:13px; font-weight:600; margin:18px 12px 4px; }
.row { display:flex; align-items:center; gap:10px; min-height:44px; padding:8px 12px; border-radius:10px; color:inherit; text-decoration:none; }
.row:active, .row.pressed { background:var(--press); } .row .mark { width:12px; flex:none; display:flex; justify-content:center; } .row .name { flex:1; min-width:0; }
.row .name > div { overflow:hidden; text-overflow:ellipsis; white-space:nowrap; } .row .sub { color:var(--dim); font-size:13px; margin-top:1px; }
.row.child { padding-left:34px; } .folder { font-weight:600; font-size:15px; } .folder .chev { color:var(--dim); transition:transform .2s; flex:none; }
.folder.folded .chev { transform:rotate(-90deg); } .folder .ficon { color:var(--dim); flex:none; }
.folder .tool { width:36px; height:36px; margin:-6px -8px -6px 0; color:var(--dim); } .children.folded, .sbody.folded { display:none; }
/* Coordinator children share the folder's page controls, with their own count and limit. */
.branch { position:relative; }
.branch > .swipe > .row { padding-left:58px; }
.branch > button { position:absolute; left:23px; top:0; width:46px; height:44px; padding:0; border:0; background:none; color:var(--accent); font-size:14px; }
.branch > .moving + button { visibility:hidden; }
.branch > button b { display:inline-block; font-size:19px; margin-right:3px; }
.branch > button[aria-expanded=true] b { transform:rotate(90deg); }
.row.nested { padding-left:56px; }
.progressChip { background:var(--fill); color:var(--accent); padding:4px 8px; border-radius:12px; font-size:13px; font-weight:600; white-space:nowrap; }
.stepDot { display:inline-block; flex:none; width:9px; height:9px; border-radius:50%; background:var(--dim); }
.stepDot.running { background:var(--accent); }
.stepDot.done { background:#34b759; }
.stepDot.review { background:var(--warn); }
.stepDot.failed { background:var(--red); }
#plan { flex:none; margin:calc(env(safe-area-inset-top) + 48px) 12px 0; max-height:32vh; overflow:auto; }
#plan:not(.hidden) + #chatScroll::before { height:0; }
#plan details, #plan .report { margin:4px 0; border-radius:12px; background:var(--fill); padding:0 12px; font-size:14px; }
#plan summary, #plan .planStep { display:flex; align-items:center; min-height:40px; gap:8px; text-decoration:none; color:inherit; }
#plan summary { cursor:pointer; font-weight:600; list-style:none; }
#plan summary::-webkit-details-marker { display:none; }
#plan summary::before { content:'›'; font-size:19px; color:var(--dim); }
#plan details[open] summary::before { transform:rotate(90deg); }
#plan .line { flex:1; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
#plan .goalLine { display:block; padding:0 0 6px; }
#plan progress { display:block; width:100%; height:6px; accent-color:var(--accent); }
#plan small { color:var(--dim); }
#plan .warning, #plan .failed small { color:var(--red); }
#plan .report { padding:10px 12px; overflow-wrap:anywhere; white-space:pre-wrap; }
#stepStop { width:100%; border:0; color:var(--red); background:var(--fill); height:44px; border-radius:20px; font-weight:600; }
#stepStop:disabled { color:var(--dim); }
#chatBar.step .mid { display:none; }
#chatBar.step .back { max-width:100%; white-space:nowrap; }
/* A section the Mac's sidebar folds: tap its title (the chevron after it, as on the Mac). */
.section.fold { display:flex; align-items:center; gap:5px; margin-top:10px; padding:8px 0 4px; cursor:pointer; -webkit-tap-highlight-color:transparent; }
.section.fold .chev { transition:transform .2s; } .section.fold.folded .chev { transform:rotate(-90deg); } .more { display:flex; gap:18px; padding:6px 12px 8px 34px; }
.children .more { padding-left:56px; } .more button { border:0; background:none; color:var(--accent); font:14px -apple-system, system-ui; padding:4px 0; }
.dot { width:8px; height:8px; border-radius:50%; background:var(--accent); } .unread-warning { color:var(--warn); font-size:13px; }
.ring { width:11px; height:11px; border-radius:50%; border:2px solid var(--c, var(--dim)); border-right-color:transparent; animation:spin 1s linear infinite; }
.ring, .aidot { --c:var(--cl, var(--dim)); }
.name .ring { display:inline-block; vertical-align:-1px; margin-left:5px; }
@media (prefers-color-scheme: dark) { .ring, .aidot { --c:var(--cd, var(--dim)); } }
@media (prefers-reduced-motion: reduce) { .ring, .spin { animation:none; } }
@keyframes spin { to { transform:rotate(360deg); } }
/* The inbox atop the list (the Mac's panel): 🔴 blocked and 🟡 to check, the time left on the right. */
.approval .reason { font-size:14px; margin:0 0 6px; white-space:pre-wrap; overflow-wrap:anywhere; }
.approval .qitem { font-size:14px; font-weight:500; margin:6px 0 2px; }
.approval .sub { color:var(--dim); font-size:13px; white-space:pre-wrap; overflow-wrap:anywhere; } .approval .sub.warn { color:var(--warn); }
.approval .opts { display:flex; flex-wrap:wrap; gap:6px; margin:4px 0; }
.approval .opts button { flex:none; font-size:14px; padding:6px 10px; border-radius:10px; background:var(--fill); color:var(--accent); }
.approval .acts { flex-wrap:wrap; } .approval .acts button { flex:1 1 40%; }
.approval textarea { width:100%; box-sizing:border-box; margin-top:8px; font:15px -apple-system, system-ui; color:var(--text); background:var(--fill);
  border:0; border-radius:10px; padding:8px 10px; resize:vertical; } .approval ol.plan { margin:4px 0 6px; padding-left:20px; font-size:14px; }
.approval ol.plan li { margin:4px 0; }
.approval .result pre { white-space:pre-wrap; overflow-wrap:anywhere; max-height:50vh; overflow:auto; font:13px -apple-system, system-ui; color:var(--text); }
.dot.red { background:var(--red); } .dot.yellow { background:#f2c200; }
/* An inbox item is one line as tall as a chat's, with its most used button (or Review/Answer, which open the sheet) and ⋯. */
.inboxhead .counts { margin-left:auto; display:flex; gap:10px; font-weight:500; } .inboxhead .counts span { display:flex; align-items:center; gap:4px; }
.inrow { cursor:pointer; -webkit-tap-highlight-color:transparent; }
.inrow .inlink { flex:1; min-width:0; display:flex; align-items:center; gap:10px; color:inherit; text-decoration:none; } .inrow:active { background:var(--press); }
.inrow .ibtn, .inrow .imore { position:relative; flex:none; height:28px; border:0; border-radius:14px; font:600 13px -apple-system, system-ui; }
.inrow .ibtn { padding:0 12px; background:var(--accent); color:#fff; }
.inrow .imore { width:28px; padding:0; background:var(--fill); color:var(--dim); font-size:15px; letter-spacing:1px; }
.inrow .ibtn::after, .inrow .imore::after { content:''; position:absolute; inset:-8px -3px; }   /* a 44pt target around the small button */
.inrow button:disabled { opacity:.5; }
/* The sheet from the bottom: an inbox item's whole card (long text scrolls only here), or a chat row's menu on a long press. */
#sheetShade { position:fixed; inset:0; z-index:7; background:#000; opacity:0; pointer-events:none; transition:opacity .3s; }
#sheet { position:fixed; left:0; right:0; bottom:0; z-index:8; max-height:82vh; overflow:auto; box-sizing:border-box; background:var(--box);
  border-radius:14px 14px 0 0; padding:6px 16px calc(14px + env(safe-area-inset-bottom)); box-shadow:0 -6px 24px rgba(0,0,0,.18);
  transform:translateY(calc(100% + 30px)); transition:transform .32s cubic-bezier(.32,.72,0,1); } body.sheet #sheet { transform:none; }
body.sheet #sheetShade { opacity:var(--shade); pointer-events:auto; }
@media (prefers-reduced-motion: reduce) { #sheet, #sheetShade { transition-duration:.01s; } }
#sheet .grab { width:36px; height:5px; border-radius:3px; background:var(--line); margin:0 auto 10px; } #sheet h3 { margin:0; font-size:17px; overflow-wrap:anywhere; }
#sheet .ssub { color:var(--dim); font-size:13px; margin:2px 0 10px; overflow-wrap:anywhere; } #sheet .ssub.red { color:var(--red); }
#sheet .openchat { display:inline-block; color:var(--accent); font-size:14px; margin-top:12px; text-decoration:none; }
.approval.sheetcard { border:0; background:none; padding:0; margin:0; box-shadow:none; } .approval.sheetcard button { font-size:15px; padding:11px; }
.approval.sheetcard .links { display:flex; justify-content:flex-end; gap:18px; margin-top:6px; }
.approval.sheetcard button.link { flex:none; background:none; color:var(--accent); font-size:14px; font-weight:400; padding:6px 2px; }
.approval.sheetcard button.link.danger, .sheetmenu .danger { color:var(--red); }
.sheetmenu { display:flex; flex-direction:column; margin-top:10px; border-radius:12px; overflow:hidden; background:var(--fill); }
.sheetmenu button { border:0; background:none; color:var(--accent); font:17px -apple-system, system-ui; padding:14px; }
.sheetmenu button + button { border-top:1px solid var(--line); } .sheetmenu button:disabled { opacity:.4; }
#sheet h3.mtitle { text-align:center; font-size:14px; font-weight:500; color:var(--dim); white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
.badge { background:var(--warn); color:#fff; font-size:12px; font-weight:600; border-radius:9px; padding:1px 7px; flex:none; }
.badge.arrived { background:#34c759; }
.result .snippet { color:var(--dim); font-size:13px; white-space:normal !important; display:-webkit-box; -webkit-line-clamp:2; -webkit-box-orient:vertical; }
mark { background:rgba(255,214,10,.45); color:inherit; border-radius:3px; padding:0 1px; }
.note { color:var(--dim); text-align:center; margin:44px 24px; line-height:1.5; }
/* An AI's request swiped to the left (as in Mail): the gray button under the row, then Undo at the bottom. */
.swipe { position:relative; overflow:hidden; border-radius:10px; }
.swipe .act { position:absolute; inset:0; display:flex; justify-content:flex-end; background:#8e8e93; border-radius:10px; }
.swipe:not(.moving) .act { visibility:hidden; }
.swipe .actbtn { width:88px; border:0; background:none; color:#fff; display:flex; flex-direction:column; align-items:center; justify-content:center; gap:2px;
  font:600 12px -apple-system, system-ui; padding:0; } .swipe > .row { position:relative; background:var(--side); transition:transform .25s cubic-bezier(.32,.72,0,1); }
.swipe > .row:active, .swipe > .row.pressed { background:linear-gradient(var(--press), var(--press)), var(--side); }
.swipe.gone { transition:height .25s, opacity .25s; opacity:0; }
/* A chat row swiped to the left: Rename, Pin, Delete (the Mac's right-click menu); held, the same in the sheet. */
.swipe.chat .act { background:none; } .swipe .actbtn.ren { background:#8e8e93; } .swipe .actbtn.pin { background:#ff9500; } .swipe .actbtn.del { background:#ff3b30; }
.swipe .actbtn:disabled { opacity:.45; } .swipe.chat > .row { -webkit-touch-callout:none; -webkit-user-select:none; user-select:none; }
.row.editing input { flex:1; min-width:0; font:16px -apple-system, system-ui; color:var(--text); background:var(--box); border:2px solid var(--accent);
  border-radius:8px; padding:5px 8px; outline:0; }
#toast { position:fixed; left:12px; right:12px; bottom:calc(env(safe-area-inset-bottom) + 14px); z-index:4; display:flex; align-items:center; gap:12px;
  padding:12px 16px; border-radius:16px; border:1px solid var(--line); background:var(--box); box-shadow:0 4px 18px rgba(0,0,0,.18); font-size:15px;
  transition:opacity .2s, transform .2s; } #toast.gone { opacity:0; transform:translateY(12px); pointer-events:none; } #toast span { flex:1; min-width:0; }
#toast button { border:0; background:none; color:var(--accent); font:600 15px -apple-system, system-ui; padding:4px 2px; }

/* The chat: the Mac transcript at phone size. */
#chatScroll { padding-bottom:12px; overflow-x:hidden; }   /* wide code and tables scroll in their own box, never the page */
#turns { padding:6px 16px 0; } .turn { display:flex; flex-direction:column; align-items:flex-start; margin:0 0 26px; }
.quoteLine,.replyBar {display:flex;align-items:center;gap:6px;max-width:100%;border:0;border-left:3px solid var(--accent);border-radius:7px;background:rgba(55,153,255,.13);padding:8px 10px;margin:5px 0;text-align:left;color:var(--accent);font-size:14px}
.quoteLine span,.quoteLine b,.replyBar span,.replyBar b {white-space:nowrap;overflow:hidden;text-overflow:ellipsis;min-width:0}
.turn:not(.mine) > .quoteLine {width:100%}
.quoteLine b {max-width:46%;flex-shrink:0}
.quoteLine span,.replyBar span {color:var(--text);font-weight:400}
.quoteLine:disabled {opacity:.78}
.replyBar button {border:0;background:none;color:inherit;padding:0;font:inherit;text-align:left;min-width:0}
.replyBar b,.replyBar span {display:block}
.replyBar button:first-child {flex:1}
.replyBar button:last-child {font-size:22px;width:36px;height:36px}
.replyStart,.replyMore,.replyPart,.replyReturn {font-size:13px;border:0;background:none;color:var(--accent);padding:6px}
.replyReturn {background:var(--box);display:block;margin:auto;border-radius:14px}
.replyFlash {animation:replyFlash 1.6s ease-out}
@keyframes replyFlash {0%,45% {background:rgba(57,151,255,.25)} 100% {background:transparent}}
.wakeLine {display:flex;align-items:center;gap:10px;color:var(--dim);font-size:14px;width:100%}
.wakeLine:after {content:"";height:1px;background:var(--fill);flex:1}
.replyDrag:before {content:"↩";position:absolute;left:-40px;top:40%;background:var(--accent);color:white;border-radius:50%;padding:6px 9px}
.replyMenu {display:flex;gap:12px;position:fixed;z-index:9999;top:40%;left:50%;transform:translateX(-50%);padding:10px 14px;border-radius:16px;background:var(--box);box-shadow:0 4px 24px #0006}
.replyMenu button {border:0;background:none;color:var(--accent);font-size:16px;padding:10px;white-space:nowrap}
.turn.mine { align-items:flex-end; margin-bottom:22px; } .turn.mine.queued { opacity:.6; }
.day { align-self:stretch; text-align:center; color:var(--dim); font-size:12px; font-weight:500; margin:4px 0 18px; }
.bubble { max-width:84%; padding:9px 14px; border-radius:18px; background:var(--fill); line-height:1.45; overflow-wrap:anywhere; font-size:16px; }
.who { display:flex; align-items:center; gap:6px; color:var(--dim); font-size:13px; font-weight:500; margin:0 0 6px; } .who .model { font-weight:400; opacity:.8; }
.aidot { width:7px; height:7px; border-radius:50%; background:var(--c, var(--dim)); flex:none; }
.opinions { display:flex; flex-wrap:wrap; gap:6px; max-width:100%; margin-top:10px; }
.opinionChip, .opinionTabs button { display:flex; align-items:center; gap:6px; max-width:100%; min-height:38px; padding:6px 12px;
  border:0; border-radius:20px; background:var(--fill); color:var(--text); font:14px -apple-system, system-ui; overflow-wrap:anywhere; }
.opinionChip:active, .opinionTabs button:active { background:var(--press); } .opinionChip .stance { color:var(--dim); }
.opinionHead { position:sticky; top:-6px; z-index:2; background:var(--box); padding:6px 0 10px; }
.opinionBar, .opinionTabs { display:flex; align-items:center; gap:6px; } .opinionTabs { overflow-x:auto; flex:1; } .opinionTabs button { flex:none; }
.opinionTabs button[aria-pressed=true] { box-shadow:inset 0 0 0 1.5px var(--accent); color:var(--accent); }
.opinionClose { min-height:44px; padding:0 4px; border:0; background:none; color:var(--accent); font-size:16px; }
.opinionQuestion { margin-top:6px; color:var(--dim); font-size:14px; white-space:nowrap; text-overflow:ellipsis; overflow:hidden; }
#sheet .turn { margin:0; overflow-wrap:anywhere; } #sheet .who { max-width:100%; }
.meta { display:flex; align-items:center; gap:4px; color:var(--dim); font-size:12px; margin-top:4px; min-height:26px; }
.meta button { border:0; background:none; color:var(--dim); display:flex; align-items:center; gap:3px; padding:4px 6px; border-radius:8px; font-size:12px; }
.meta button:active { background:var(--press); } .pics { display:flex; gap:6px; flex-wrap:wrap; justify-content:flex-end; margin-bottom:6px; max-width:100%; }
.turn:not(.mine) .pics { justify-content:flex-start; margin:8px 0 0; }
.pics img { max-width:200px; max-height:200px; border-radius:12px; display:block; object-fit:cover; } .turn:not(.mine) .pics img { max-width:100%; max-height:none; }
/* A picture that did not come after its retries: a box that says to tap it (the broken-image icon alone said nothing). */
.pics img.broken { min-width:140px; min-height:70px; border:1px dashed var(--dim); color:var(--dim); font-size:13px; }
/* Pictures where the answer put them ([Picture N] lines); two or more share the line, as on the Mac. */
.md .pics.inline { margin:8px 0; justify-content:flex-start; align-items:flex-start; } .md .pics.pair img { max-width:calc(50% - 3px); min-width:0; }
.md .pics.inline span { color:var(--dim); } .status { display:flex; align-items:center; gap:8px; color:var(--dim); font-size:14px; margin-top:4px; }
.status.warn { color:var(--warn); }
.spin { width:13px; height:13px; border-radius:50%; border:2px solid currentColor; border-right-color:transparent; animation:spin .9s linear infinite; flex:none; opacity:.8; }
.error { color:var(--red); font-size:14px; margin-top:6px; } .found { animation:found 2.4s ease-out; border-radius:12px; }
@keyframes found { 0%, 40% { background:rgba(255,214,10,.22); } 100% { background:transparent; } }

/* Answers' markdown, sized like the Mac's 15 pt text with its line spacing. */
.md { width:100%; font-size:16px; line-height:1.6; overflow-wrap:anywhere; } .md p { margin:0 0 10px; } .md > :last-child { margin-bottom:0; }
.md h1, .md h2, .md h3, .md h4 { line-height:1.3; margin:16px 0 8px; }
.md h1 { font-size:21px; } .md h2 { font-size:19px; } .md h3 { font-size:17px; } .md h4 { font-size:16px; } .md > :first-child { margin-top:0; }
.md a { color:var(--accent); text-decoration:none; }
/* A file an answer links to (RemoteFiles): its kind after the name; tapped, the read-only viewer in the sheet. */
.md a.flink .fbadge { font:600 10px ui-monospace, Menlo, monospace; color:var(--dim); margin-left:4px; }
#sheet .fhead { display:flex; align-items:flex-start; gap:10px; } #sheet .fhead > div { flex:1; min-width:0; }
#sheet .fclose { border:0; background:none; color:var(--accent); font-size:16px; min-height:44px; padding:0 4px; }
#sheet .fview { font-size:16px; line-height:1.6; overflow-wrap:anywhere; } #sheet .fview img { display:block; max-width:100%; height:auto; margin:0 auto 8px; border-radius:6px; touch-action:pinch-zoom; }
#sheet .fview .fpage { color:var(--dim); font-size:12px; text-align:center; margin:2px 0 14px; } #sheet .fview pre { white-space:pre-wrap; font:13px ui-monospace, Menlo, monospace; } .md code { font:14px ui-monospace, Menlo, monospace; background:var(--fill); padding:1px 5px; border-radius:5px; }
/* Fenced blocks as cards (the Mac's CodeCard): label and buttons on a head that stays under the bar while the card is on screen.
   Prose (```text) wraps in the normal font; code keeps its lines and scrolls sideways. */
.md .code { margin:0 0 10px; border:0.5px solid var(--line); border-radius:10px; background:var(--fill); }
.md .chead { position:sticky; top:calc(env(safe-area-inset-top) + 48px); z-index:1; display:flex; align-items:center; gap:6px;
  padding:4px 4px 4px 12px; border-radius:10px 10px 0 0; background:color-mix(in srgb, var(--text) 8%, var(--bg)); color:var(--dim); font-size:13px; }
.md .chead span { flex:1; min-width:0; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
.md .chead button { flex:none; min-height:36px; min-width:44px; padding:0 12px; border:0; border-radius:8px; background:var(--fill); color:var(--text); font-size:14px; }
.md .chead button:disabled { opacity:.4; } .md pre { margin:0; padding:12px; overflow-x:auto; line-height:1.45; }
.md pre code { background:none; padding:0; font-size:13px; white-space:pre; }
.md .code.text pre code { font:16px/1.55 -apple-system, system-ui, sans-serif; white-space:pre-wrap; overflow-wrap:anywhere; }
.md .code.long:not(.open) pre { max-height:16em; overflow-y:hidden; -webkit-mask-image:linear-gradient(#000 70%, transparent); mask-image:linear-gradient(#000 70%, transparent); }
.md .cmore { display:block; width:100%; min-height:40px; border:0; background:none; color:var(--accent); font-size:15px; }
.md blockquote { margin:0 0 10px; padding:0 0 0 12px; border-left:3px solid var(--line); color:var(--dim); }
.md hr { border:0; border-top:1px solid var(--line); margin:14px 0; } .md .list { margin:0 0 10px; }
.md .li { display:flex; gap:8px; padding-left:calc(var(--lvl) * 18px); margin:3px 0; } .md .li .mk { flex:none; min-width:12px; color:var(--dim); text-align:right; }
.md .li > div { flex:1; min-width:0; } .md .tablewrap { overflow-x:auto; margin:0 0 10px; } .md table { border-collapse:collapse; font-size:14px; line-height:1.4; }
.md th, .md td { border:1px solid var(--line); padding:6px 9px; text-align:left; vertical-align:top; } .md th { background:var(--fill); font-weight:600; }

/* Approval cards like the Mac's banner. */
#approvals { padding:0 16px; }
.approval { background:var(--box); border:1px solid var(--warn); border-radius:16px; padding:14px; margin:0 0 16px; box-shadow:0 2px 10px rgba(0,0,0,.06); }
.approval b { display:block; margin-bottom:4px; } .approval details { color:var(--dim); font-size:13px; margin:6px 0; }
.approval details pre { white-space:pre-wrap; overflow-wrap:anywhere; max-height:40vh; overflow:auto; } .approval .buttons { display:flex; gap:10px; margin-top:10px; }
.approval button { flex:1; font-size:16px; font-weight:500; padding:10px; border-radius:12px; border:0; }
.allow { background:var(--accent); color:#fff !important; } .deny { background:var(--fill); } .approval button.scope { background:var(--fill); color:var(--accent); }
.approval button:disabled { opacity:.5; }
/* The assistant: a chat like any other (mine on the right, its answers in markdown); only a decision gets a card. */
.apill { align-self:center; color:var(--dim); font-size:12px; font-weight:500; background:var(--fill); border-radius:11px; padding:3px 10px; margin:0 0 10px; }
.aforgot { color:var(--dim); font-size:13px; font-style:italic; }
.acard { align-self:stretch; background:var(--box); border:1px solid var(--line); border-radius:14px; padding:11px 13px; margin:10px 0 2px; }
.acard.taint { border-color:var(--warn); }
.acard .atag { display:flex; align-items:center; gap:6px; color:var(--warn); font-size:12px; font-weight:600; margin-bottom:3px; }
.acard .atag::before { content:''; width:7px; height:7px; border-radius:50%; background:currentColor; }
.acard b { display:block; font-size:16px; font-weight:600; line-height:1.35; overflow-wrap:anywhere; }
.asub { color:var(--dim); font-size:13px; line-height:1.45; white-space:pre-wrap; overflow-wrap:anywhere; margin-top:3px; } .asub.warn { color:var(--warn); }
.acard .buttons { display:flex; flex-wrap:wrap; gap:8px; margin-top:10px; }
.acard button, .achips button, .amenu button { border:0; border-radius:10px; font-size:15px; font-weight:500; padding:7px 14px; }
.acard button.deny { color:var(--text); } .acard button:disabled, .achips button:disabled, .amenu button:disabled { opacity:.5; }
.adone { align-self:stretch; color:var(--dim); font-size:13px; margin:8px 0 2px; }
.adone summary { list-style:none; cursor:pointer; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; padding:3px 0; }
.adone summary::-webkit-details-marker { display:none; } .adone summary::after { content:' ›'; } .adone[open] summary::after { content:' ⌄'; }
.who + .adone { margin-top:0; } .meta .amore { font-size:17px; line-height:1; padding:2px 8px 6px; }
.adone .asub { padding:2px 0 0 14px; border-left:2px solid var(--line); margin:4px 0 0 2px; }
.achips { align-self:stretch; display:flex; flex-direction:column; gap:2px; margin-top:6px; color:var(--dim); font-size:13px; }
.achips > div { display:flex; align-items:center; gap:6px; min-width:0; }
/* One line like the Mac's pill (a settings change can carry a long JSON with no space, which pushed the whole lane
   sideways); tap it for the whole text. */
.achips > div > span { flex:1; min-width:0; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
.achips > div.full > span { white-space:normal; overflow-wrap:anywhere; }
.aline { align-self:stretch; display:flex; align-items:center; gap:6px; background:var(--fill); border-radius:14px; padding:5px 12px; color:var(--dim); font-size:13px; }
.aline::before { content:'↳'; flex:none; } .aline span { flex:1; min-width:0; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
.aline.full span { white-space:normal; overflow-wrap:anywhere; } .achips button { flex:none; background:none; color:var(--accent); font-size:13px; padding:2px 4px; }
.aweb { align-self:stretch; min-width:0; color:var(--dim); font-size:13px; }
.aweb summary, .awebpill { display:inline-block; background:var(--fill); border-radius:16px; padding:6px 10px; } .aweb summary { cursor:pointer; list-style:none; }
.aweb summary::-webkit-details-marker { display:none; } .aweb summary::after { content:' ›'; } .aweb[open] summary::after { content:' ⌄'; }
.awebsources { margin:6px 0 0 9px; padding-left:9px; border-left:2px solid var(--line); overflow-wrap:anywhere; } .awebsources > div { margin:5px 0; }
.awebsources a { display:block; color:var(--accent); } .awebsources small { display:block; font-size:12px; }
.awebresearch { margin:0 0 12px; color:var(--dim); font-size:13px; }
.awebresearch button { font:inherit; color:inherit; background:none; border:0; padding:0; opacity:.65; }
.alink { display:inline-block; color:var(--accent); font-size:14px; text-decoration:none; margin-top:6px; } .amenu { display:none; }
#turns.aworking .amenu [data-assistant^="forget/"] { display:none; } #turns.aworking .meta:has(.amenu > [data-assistant^="forget/"]:only-child) .amore { display:none; }
/* 활동: the folded gray line for background work in the lane, and the sheet's rows and steps. */
.afold { display:block; border:0; background:var(--fill); color:var(--dim); font:500 12px -apple-system, system-ui; border-radius:12px; padding:5px 12px; margin:0 auto 22px; }
#activityTool { position:relative; }
#activityTool.live::after { content:''; position:absolute; top:10px; right:10px; width:7px; height:7px; border-radius:50%; background:#30d158; }
.actbar { display:flex; align-items:center; gap:8px; margin:2px 0 8px; } .actbar h3 { flex:1; }
.actbar select { font:15px -apple-system, system-ui; color:var(--accent); background:none; border:0; }
.actfilters { display:flex; gap:6px; flex-wrap:wrap; margin-bottom:8px; }
.actfilters button { border:0; border-radius:14px; padding:5px 11px; font:500 13px -apple-system, system-ui; background:var(--fill); color:var(--text); }
.actfilters button.on { background:var(--accent); color:#fff; } .actfilters button.red:not(.on) { color:#ff453a; }
.actnote { color:var(--dim); font-size:12px; margin:0 0 6px; display:flex; align-items:center; gap:6px; } .actnote.warn { color:var(--warn); }
.arow { display:flex; align-items:flex-start; gap:10px; width:100%; border:0; background:none; color:inherit; text-align:left; padding:9px 4px; border-bottom:1px solid var(--line); font:15px -apple-system, system-ui; }
.arow.mark { background:var(--press); border-radius:8px; } .arow .adot { flex:none; width:9px; height:9px; border-radius:50%; margin-top:5px; }
.arow .atime { flex:none; color:var(--dim); font-variant-numeric:tabular-nums; } .arow .amain { flex:1; min-width:0; }
.arow .amain b { display:block; font-weight:500; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
.arow .amain small { display:block; color:var(--dim); font-size:12px; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
.arow .amain small i { font-style:normal; color:var(--warn); } .actback { border:0; background:none; color:var(--accent); font-size:15px; padding:4px 0; }
.asteps { margin:10px 0 0; } .astep { position:relative; padding:0 0 14px 22px; }
.astep::before { content:''; position:absolute; left:4px; top:4px; width:10px; height:10px; border-radius:50%; background:var(--c); }
.astep:not(:last-child)::after { content:''; position:absolute; left:8px; top:16px; bottom:0; width:2px; background:var(--line); }
.astep > b { display:block; font-size:15px; margin-bottom:4px; }
.astep .abox { background:var(--fill); border-radius:10px; padding:8px 10px; margin-top:4px; font-size:13px; line-height:1.45; white-space:pre-wrap; overflow-wrap:anywhere; }
.astep details { background:var(--fill); border-radius:10px; padding:8px 10px; margin-top:6px; font-size:13px; }
.astep details summary { font-weight:600; overflow-wrap:anywhere; } .astep details summary small { font-weight:400; color:var(--dim); }
.astep .kv { color:var(--dim); font-size:12px; margin-top:6px; }
.astep pre { margin:2px 0 0; white-space:pre-wrap; overflow-wrap:anywhere; font:12px ui-monospace, Menlo, monospace; color:var(--text); }
.astep pre.bad { color:#ff453a; } .astep .red { color:#ff453a; }
.actfoot { color:var(--dim); font-size:12px; border-top:1px solid var(--line); padding-top:8px; margin-top:4px; } .meta.open .amenu { display:flex; }
.amenu button { background:var(--fill); color:var(--red); font-size:13px; padding:4px 10px; } #pick[hidden] { display:none; }
#boardPanel { position:absolute; z-index:3; left:10px; right:10px; top:calc(env(safe-area-inset-top) + 52px); max-height:55vh; overflow:auto;
  background:var(--box); border:1px solid var(--line); border-radius:14px; box-shadow:0 6px 24px rgba(0,0,0,.2); padding:12px 14px; }
#boardPanel > b { display:block; font-size:15px; margin-bottom:6px; }
#boardTabs { display:flex; background:var(--fill); border-radius:9px; padding:2px; margin-bottom:8px; } #boardPanel [hidden] { display:none; }
#boardTabs button { flex:1; border:0; background:none; color:var(--dim); font-size:13px; font-weight:600; padding:6px 0; border-radius:7px; }
#boardTabs button[aria-selected="true"] { background:var(--box); color:var(--text); box-shadow:0 1px 3px rgba(0,0,0,.15); }
#boardText { white-space:pre-wrap; overflow-wrap:anywhere; font-size:13px; line-height:1.5; }
#boardRoutines .aroutine, #boardEngines .aroutine { display:flex; align-items:center; gap:8px; padding:6px 0; border-top:1px solid var(--line); }
#boardRoutines .aroutine:first-child, #boardEngines .aroutine:first-child { border-top:0; }
#boardRoutines .aroutine span, #boardEngines .aroutine span { flex:1; font-size:15px; }
#boardRoutines .aroutine i, #boardEngines .aroutine i { font-style:normal; color:var(--dim); font-size:12px; }
/* On and off: an iOS switch, the whole row's height. */
:is(#boardRoutines, #boardEngines, #perm) .sw { position:relative; flex:none; width:51px; height:31px; border:0; padding:0; border-radius:16px; background:var(--fill); transition:background .2s; }
:is(#boardRoutines, #boardEngines, #perm) .sw::after { content:''; position:absolute; left:2px; top:2px; width:27px; height:27px; border-radius:50%; background:#fff; box-shadow:0 2px 4px rgba(0,0,0,.25); transition:transform .2s; }
:is(#boardRoutines, #boardEngines, #perm) .sw[aria-checked="true"] { background:#34c759; }
:is(#boardRoutines, #boardEngines, #perm) .sw[aria-checked="true"]::after { transform:translateX(20px); }
:is(#boardRoutines, #boardEngines, #perm) .sw:disabled { opacity:.6; }
#boardEngines .aeng { flex:none; min-width:36px; height:36px; border:0; border-radius:8px; background:var(--fill); color:var(--text); font-size:14px; }
#boardEngines .aeng:disabled { opacity:.35; } #boardEngines .note { color:var(--dim); font-size:12px; padding-top:6px; }
/* The assistant's "Next 22:00 · …" opens the same panel as the board button. */
#chatSub.tap { pointer-events:auto; cursor:pointer; } #chatSub.tap::after { content:' ›'; }
/* Permissions use the chat's full-screen navigation and the assistant board's switches. */
#chatScroll.permissions { background:var(--side); }
#perm { max-width:620px; margin:auto; padding:8px 0 calc(18px + env(safe-area-inset-bottom)); overflow-wrap:anywhere; }
#perm h3 { font-size:14px; font-weight:500; margin:22px 12px 6px; color:var(--dim); } #perm .group { background:var(--box); border-radius:14px; overflow:hidden; }
#perm button:not(.sw) { border:0; background:none; padding:0; color:var(--accent); } #perm button:disabled { opacity:.55; }
#perm button:enabled:active { background:var(--press); }
#perm .pr, #perm button.pr { display:flex; align-items:center; gap:10px; padding:11px 14px; width:100%; min-height:46px; color:inherit; text-align:left; }
#perm .pr + .pr { border-top:.5px solid var(--line); } #perm .label { flex:1; min-width:0; } #perm .value { color:var(--dim); text-align:right; max-width:65%; }
#perm .chev { flex:none; color:var(--dim); transform:rotate(-90deg); } #perm [aria-expanded="true"] .chev { transform:none; }
#perm small, #perm .foot { display:block; font-size:13px; line-height:1.4; color:var(--dim); white-space:pre-wrap; } #perm .foot { margin:6px 12px; }
#perm .live { margin:6px 0 16px; background:rgba(255,59,48,.09); border:1px solid rgba(255,59,48,.28); } #perm .live h3 { margin:12px 14px 0; font-weight:600; }
#perm .live button, #perm .live h3, #perm .warning, #perm button.unpair { color:var(--red); } #perm .live .pr { padding-block:2px; }
#perm .live button { min-height:44px; min-width:44px; font-weight:600; } #perm button.center { justify-content:center; text-align:center; }
#perm .pair { text-align:center; padding:12px; margin-bottom:12px; } #perm .pair button { min-height:44px; display:block; margin:auto; font-weight:600; }
#perm .digits { font-size:36px; font-variant-numeric:tabular-nums; letter-spacing:.14em; margin:6px 0; }
#perm .segments { display:flex; padding:3px; border-radius:11px; background:var(--fill); gap:2px; }
#perm .segments button { flex:1; min-width:0; color:inherit; font-size:13px; line-height:1.25; padding:5px 3px; min-height:40px; border-radius:9px; }
#perm .segments [aria-pressed="true"] { background:var(--box); box-shadow:0 1px 4px rgba(0,0,0,.2); font-weight:600; } #perm .choices { flex-wrap:wrap; }
#perm .choices .segments { flex:1 0 100%; } #perm .dim { color:var(--dim); } #perm .status { width:10px; height:10px; border-radius:50%; background:var(--dim); }
#perm .status.ok { background:#34c759; } #sheet .permDetail { font-size:15px; line-height:1.4; margin-top:8px; white-space:pre-wrap; }
#sheet .sheetmenu .danger { color:var(--red); font-weight:600; }
/* The update screen (#update) and the list's update row. */
.upd { padding:8px 0 24px; line-height:1.5; } .upd .kv { display:flex; justify-content:space-between; gap:12px; padding:10px 0; border-bottom:1px solid var(--line); }
.upd .kv span { color:var(--dim); } .upd .kv b { font:600 15px ui-monospace, Menlo, monospace; }
.upd .state { display:flex; align-items:flex-start; gap:8px; margin:14px 0 4px; } .upd .state .spin { margin-top:5px; }
.upd .small { color:var(--dim); font-size:13px; overflow-wrap:anywhere; }
.upd .ok { color:#2e9d4b; font-weight:500; margin:12px 0; } .upd .fail { color:var(--red); font-weight:500; margin:12px 0; }
.upd .avail { margin:16px 0 8px; font-weight:600; } .upd .buttons { display:flex; gap:10px; margin:14px 0; }
.upd button { flex:1; font-size:16px; font-weight:500; padding:10px; border-radius:12px; border:0; } .upd button:disabled { opacity:.5; }
.upd .last { margin-top:22px; padding-top:12px; border-top:1px solid var(--line); } .updrow { margin:4px 10px 0; background:var(--fill); }
.updrow .name > div { white-space:normal !important; }

#usagePanel { width:min(560px, calc(100% - 24px)); max-height:calc(100% - env(safe-area-inset-top) - env(safe-area-inset-bottom) - 24px);
  border:1px solid var(--line); border-radius:20px; padding:0; background:var(--bg); color:var(--text); } #usagePanel[open] { display:flex; flex-direction:column; }
#usagePanel::backdrop { background:rgba(0,0,0,.44); }
.usageHead, .usageFoot { display:flex; align-items:center; justify-content:space-between; gap:12px; padding:10px 14px; }
.usageHead { border-bottom:1px solid var(--line); } .usageHead h2 { font-size:18px; margin:0; }
.usageFoot { border-top:1px solid var(--line); font-size:13px; color:var(--dim); }
.usageHead button, .usageFoot button { flex:none; min-height:44px; padding:6px 10px; border:0; border-radius:10px; background:var(--fill); color:var(--accent); }
.usageFoot button:disabled { opacity:.5; } #usageAge, #usageAccounts { min-width:0; overflow-wrap:anywhere; }
#usageAccounts { min-height:0; overflow:auto; overscroll-behavior:contain; padding:0 14px 14px; }
#usageStatus { color:var(--dim); font-size:13px; padding:0 14px; margin:0; } #usageStatus:not(:empty) { padding-bottom:8px; }
/* Like the menu bar: a header, then per AI one row per account (bar, % left, time to refill); tap a row for its details. */
.usageCols, .usageRow { display:grid; grid-template-columns:minmax(0, 1fr) 7.4rem 7.4rem; gap:6px; align-items:center; }
.usageCols { color:var(--dim); font-size:12px; font-weight:500; padding:10px 0 0; } .usageGroup h3 { color:var(--cl, var(--text)); font-size:13px; margin:12px 0 2px; }
@media (prefers-color-scheme: dark) { .usageGroup h3 { color:var(--cd, var(--text)); } }
.usageRow { width:100%; min-height:36px; padding:4px 0; border:0; background:none; color:var(--text); font:inherit; text-align:start; }
.usageName { display:flex; align-items:baseline; gap:4px; min-width:0; font-size:15px; }
.usageName > span:first-child { flex:0 1 auto; min-width:0; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
.usageMark { flex:none; color:var(--dim); font-size:13px; } .usageMark.usageWarn { color:var(--warn); } .usageSmall, .usageTime { color:var(--dim); font-size:13px; }
.usagePlan { flex:0 100 auto; min-width:0; max-width:2.6em; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
.usageSpan { grid-column:2 / -1; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; } .usageLogin { color:var(--warn); }
.usageCell { display:flex; align-items:center; gap:5px; min-width:0; white-space:nowrap; }
.usageLeft { width:2.5em; text-align:right; font-size:14px; font-weight:600; font-variant-numeric:tabular-nums; color:var(--remaining, var(--text)); }
.usageTime { font-variant-numeric:tabular-nums; overflow:hidden; text-overflow:ellipsis; }
.usageLow { --remaining:var(--warn); } .usageCritical { --remaining:var(--red); }
.usageBar { flex:none; width:22px; height:5px; border-radius:5px; background:var(--fill); }
.usageBar i { display:block; height:100%; border-radius:inherit; background:var(--remaining, var(--text)); opacity:.8; }
.usageDetail { margin:2px 0 6px; padding:8px 12px; border-radius:10px; background:var(--fill); } .usageDetail p { margin:2px 0; overflow-wrap:anywhere; }
/* Narrow phones: the menu bar's compact style, numbers only. */
@media (max-width:359px) {
  .usageCols, .usageRow { grid-template-columns:minmax(0, 1fr) 5.6rem 5.6rem; } .usageBar { display:none; }
}

/* The message box: one rounded card, text on top, + on the left and send on the right (the Mac's composer). */
footer { position:relative; padding:6px 10px max(10px, calc(env(safe-area-inset-bottom) - 6px)); background:var(--bg); } body.kbd footer { padding-bottom:6px; }
.box { border-radius:22px; border:1px solid var(--line); background:var(--box); box-shadow:0 3px 12px rgba(0,0,0,.07); padding:10px 10px 8px 14px; }
.box textarea { display:block; width:100%; resize:none; border:0; outline:0; background:none; color:var(--text); padding:2px 0 6px;
  font:16px/1.4 -apple-system, system-ui; max-height:160px; } .box textarea::placeholder { color:var(--dim); } .boxrow { display:flex; align-items:center; gap:8px; }
.boxrow .hint { color:var(--dim); font-size:13px; }
.round { width:32px; height:32px; border-radius:16px; flex:none; display:flex; align-items:center; justify-content:center; padding:0; }
#pick { border:1px solid var(--line); background:none; color:var(--dim); } #send { border:0; background:var(--accent); color:#fff; }
#send:disabled { background:var(--fill); color:var(--dim); }
/* Stop (the Mac's gray ■): a 44 pt touch area around the 32 pt circle, kept apart from send so a tap does not miss. */
#stop { position:relative; margin-right:6px; border:0; background:var(--fill); color:var(--text); } #stop::before { content:''; position:absolute; inset:-6px; }
#stop:disabled { color:var(--dim); }
/* Messages waiting after a Stop (or behind the answer): the Mac's "Send now" above the box. */
.queuebar { display:flex; align-items:center; gap:10px; margin:0 4px 6px; color:var(--dim); font-size:13px; } .queuebar span { flex:1; }
.queuebar button { border:0; border-radius:15px; min-height:30px; padding:0 14px; background:var(--accent); color:#fff; font-size:14px; }
.queuebar button:disabled { opacity:.5; } #thumbs { display:flex; gap:8px; overflow-x:auto; } #thumbs:not(:empty) { margin:2px 0 8px; padding-top:6px; }
.thumb { position:relative; flex:none; } .thumb img { width:58px; height:58px; object-fit:cover; border-radius:10px; display:block; }
.thumb button { position:absolute; top:-6px; right:-6px; width:22px; height:22px; border-radius:11px; border:0; background:rgba(0,0,0,.7); color:#fff;
  font-size:12px; line-height:22px; padding:0; }
.readonly { display:flex; align-items:center; justify-content:center; gap:8px; color:var(--dim); font-size:14px; border-radius:20px;
  border:1px solid var(--line); background:var(--fill); padding:12px; }
/* @ or a first "/" being typed: the Mac's lists above the message box (who answers, or how). */
.picker { margin:0 0 6px; padding:4px; border-radius:16px; border:1px solid var(--line); background:var(--box); box-shadow:0 3px 12px rgba(0,0,0,.1);
  max-height:38vh; overflow-y:auto; }
.pick { display:flex; align-items:center; gap:9px; width:100%; height:40px; padding:0 10px; border:0; border-radius:11px; background:none;
  color:var(--text); font:15px -apple-system, system-ui; text-align:left; } .pick.on { background:rgba(0,122,255,.16); } .pick .aidot { width:8px; height:8px; }
.pick .plabel { flex:1; min-width:0; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; } .pick .ptitle { flex:none; font-weight:600; }
.pick code { flex:1; min-width:0; font:13px ui-monospace, Menlo, monospace; color:var(--dim); }
.pick .pright { flex:none; max-width:55%; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; color:var(--dim); font-size:12px; }
.pickNote { color:var(--dim); font-size:11px; text-align:center; padding:2px 0 3px; } .pick .check { flex:none; color:var(--accent); font-size:14px; }
/* "/draw " typed first: the picture options (the Mac's DrawPanel), what would be drawn, and why not in red. */
.dhead { display:flex; align-items:center; gap:8px; padding:4px 8px; font-size:13px; }
.dhead b { flex:none; } .dhead .dim { flex:1; min-width:0; color:var(--dim); font-size:11px; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
.dhead button { flex:none; border:0; background:none; color:var(--accent); font-size:13px; padding:4px 2px; }
.dratios { display:flex; gap:5px; flex-wrap:wrap; padding:2px 8px 4px; align-items:center; font-size:12px; color:var(--dim); }
.dratios button { border:0; border-radius:12px; padding:5px 9px; background:var(--fill); color:var(--text); font:12px ui-monospace, Menlo, monospace; }
.dratios button.on { background:rgba(0,122,255,.2); } .pick code.oname { flex:none; width:64px; color:#e8912d; }
.pick .osum { flex:1; min-width:0; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; font-size:14px; }
.dex { padding:2px 10px; font:12px ui-monospace, Menlo, monospace; color:var(--dim); }
.dread { margin:4px 6px 2px; padding:6px 9px; border-radius:9px; font-size:12px; background:rgba(52,199,89,.12); color:#2a9d4b; }
.dread.bad { background:rgba(255,59,48,.1); color:#e0352b; }
.made { display:flex; align-items:center; gap:8px; justify-content:flex-start; color:var(--dim); font-size:12px; margin:-2px 0 8px; font-variant-numeric:tabular-nums; }
.made button { border:0; background:none; color:var(--accent); font-size:12px; padding:4px 2px; }
/* The chips between + and send (the Mac's account, model and thinking pickers): Auto gray, a pick in the accent. */
#chips { display:flex; align-items:center; gap:10px; min-width:0; flex:0 1 auto; overflow:hidden; }
.chip { display:flex; align-items:center; gap:4px; min-width:0; flex:0 1 auto; border:0; background:none; padding:6px 1px; color:var(--dim);
  font:13px -apple-system, system-ui; } .chip span:not(.aidot) { overflow:hidden; text-overflow:ellipsis; white-space:nowrap; } .chip svg, .chip .aidot { flex:none; }
.chip.on { color:var(--accent); } .chip:disabled { opacity:.4; } .chip.account { max-width:120px; } .chip.model { max-width:96px; } .chip.effort { flex-shrink:0; }
#toBottom { position:absolute; left:50%; top:-44px; margin-left:-17px; width:34px; height:34px; border-radius:17px; border:1px solid var(--line);
  background:var(--box); color:var(--text); box-shadow:0 1px 5px rgba(0,0,0,.2); display:flex; align-items:center; justify-content:center; padding:0;
  transition:opacity .15s; } #toBottom.gone { opacity:0; pointer-events:none; }

/* Photos dragged over the chat: the whole screen takes them (a tint and a dashed frame; events pass through to the chat). */
#dropZone { position:absolute; inset:0; z-index:5; pointer-events:none; display:flex; align-items:center; justify-content:center; background:rgba(0,122,255,.16); }
#dropZone::before { content:''; position:absolute; inset:calc(env(safe-area-inset-top) + 10px) 10px calc(env(safe-area-inset-bottom) + 10px);
  border:2px dashed var(--accent); border-radius:20px; } #dropZone.no { background:rgba(128,128,128,.16); } #dropZone.no::before { border-color:var(--dim); }
.dropCard { display:flex; flex-direction:column; align-items:center; gap:6px; padding:0 32px; text-align:center; color:var(--text); }
.dropCard svg { color:var(--accent); } #dropZone.no .dropCard svg { color:var(--dim); }
.dropCard b { font-size:17px; } .dropCard small { color:var(--dim); font-size:13px; }

/* A project's info (the Mac's Project info tab), only to read: its sections one under another. */
.info { padding:4px 16px 28px; } .isum { color:var(--dim); font-size:13px; margin:2px 0 4px; } .isec { margin-top:22px; }
.isec h3 { display:flex; align-items:baseline; gap:8px; font-size:16px; font-weight:600; margin:0 0 6px; }
.isec h3 small { color:var(--dim); font-size:12px; font-weight:400; } .ihint { color:var(--dim); font-size:12px; margin:0 0 6px; line-height:1.4; }
.irow { display:flex; align-items:center; gap:9px; padding:8px 10px; border-radius:10px; background:var(--fill); margin-top:6px; }
.irow.work { background:rgba(0,122,255,.1); box-shadow:inset 0 0 0 1px rgba(0,122,255,.45); }
.irow .ic { flex:none; width:18px; display:flex; justify-content:center; color:var(--dim); } .irow.work .ic { color:var(--accent); }
.irow .im { flex:1; min-width:0; } .irow.dim .im { opacity:.55; } .irow .im > div { overflow:hidden; text-overflow:ellipsis; white-space:nowrap; font-size:14px; }
.irow .im .p { color:var(--dim); font-size:12px; margin-top:1px; -webkit-user-select:text; user-select:text; }
.irow .iright { flex:none; color:var(--dim); font-size:12px; text-align:right; }
.ibadge { font-size:10px; font-weight:500; color:var(--dim); background:var(--fill); padding:1px 6px; border-radius:8px; margin-left:5px; }
.iwork { color:var(--accent); font-size:11px; margin-left:5px; } .imiss { color:var(--red); font-size:11px; font-weight:500; margin-left:5px; }
.ikind { font-size:13px; font-weight:600; color:var(--dim); margin:12px 0 0; }
.itodo .im > div { white-space:normal; display:-webkit-box; -webkit-line-clamp:2; -webkit-box-orient:vertical; } .itodo .iright { font-weight:500; }
.st-needsYou { color:var(--warn) !important; } .st-review { color:#c9a400 !important; } .st-running { color:var(--accent) !important; } .st-ready { color:#34c759 !important; }
.ionly { color:var(--dim); font-size:12px; text-align:center; margin-top:26px; }

/* The chat's notes (the Mac's 메모 panel): a sheet that slides in from the right over the chat, under a shade. */
#notes { position:fixed; top:0; bottom:0; right:0; width:min(88vw, 400px); z-index:6; display:flex; flex-direction:column; background:var(--bg);
  padding:env(safe-area-inset-top) 0 env(safe-area-inset-bottom); box-shadow:-6px 0 24px rgba(0,0,0,.18);
  transform:translateX(calc(100% + 30px)); transition:transform .38s cubic-bezier(.32,.72,0,1); will-change:transform; }
#notesShade { position:fixed; inset:0; z-index:5; background:#000; opacity:0; pointer-events:none; transition:opacity .38s cubic-bezier(.32,.72,0,1); }
body.notes #notes { transform:none; } body.notes #notesShade { opacity:var(--shade); pointer-events:auto; }
body.ndrag #notes, body.ndrag #notesShade, body.ninstant #notes, body.ninstant #notesShade { transition:none !important; }
.nbar { display:flex; align-items:center; gap:8px; height:48px; padding:0 6px 0 16px; flex:none; } .nbar b { font-size:17px; font-weight:600; }
.nbar .nstate { color:var(--dim); font-size:12px; }
#notesDone, #notesBack, #notesAdd { border:0; background:none; color:var(--accent); font:600 17px -apple-system, system-ui; padding:8px 10px; }
#notesText { flex:1; min-height:200px; margin:4px 0 8px; padding:12px; border:1px solid var(--line); border-radius:14px; background:var(--box); color:var(--text);
  font:16px/1.45 -apple-system, system-ui; resize:none; outline:0; } #notesText::placeholder { color:var(--dim); }
#notesList, #notesOne { flex:1; min-height:0; overflow-y:auto; padding:0 12px 8px; -webkit-overflow-scrolling:touch; }
#notesOne { display:flex; flex-direction:column; } #notesOne.hidden, #notesList.hidden { display:none; }
.ncard { position:relative; border-radius:14px; padding:10px 12px 9px 18px; margin:0 0 10px; border:1px solid var(--nc); background:color-mix(in srgb, var(--nc) 24%, var(--bg)); }
.ncard::before { content:''; position:absolute; left:0; top:0; bottom:0; width:5px; border-radius:14px 0 0 14px; background:var(--nc); }
.ncard b { display:block; font-size:16px; font-weight:600; margin-bottom:4px; } .ncard .np { font-size:14px; line-height:1.4; white-space:pre-line; overflow:hidden; max-height:2.8em; }
.ncard small { display:block; color:var(--dim); font-size:12px; margin-top:5px; } .ncard.done { opacity:.55; }
.nt-yellow { --nc:#e8c02e; } .nt-blue { --nc:#4d8cfa; } .nt-green { --nc:#45bd6b; } .nt-pink { --nc:#ee5c94; } .nt-gray { --nc:#8c8c8c; }
#noteTitle { border:0; background:none; color:var(--text); font:600 22px -apple-system, system-ui; padding:4px 0; outline:0; width:100%; }
.nmeta { color:var(--dim); font-size:12px; margin-bottom:8px; } .nrow { display:flex; gap:14px; margin:6px 0 10px; }
.nrow button, .nhist button { border:0; background:none; color:var(--accent); font:15px -apple-system, system-ui; padding:4px 0; }
.nline { font-size:15px; line-height:1.45; padding:3px 8px; white-space:pre-wrap; min-height:1.45em; }
.nline.ai { background:rgba(60,120,255,.22); border-left:3px solid #4d8cfa; border-radius:6px; margin:3px 0; padding:6px 8px; }
.nline.ai small { float:right; color:#79a6ff; font-size:11px; margin-left:8px; }
.nhist { background:var(--box); border-radius:14px; padding:8px 12px; margin:6px 0; font-size:13px; } .nhist div { color:var(--dim); }
.nhint { color:var(--dim); font-size:12px; padding:8px 16px 10px; flex:none; } #notesTool { color:var(--accent); }

#viewer { position:fixed; inset:0; z-index:10; background:rgba(0,0,0,.92); display:flex; align-items:center; justify-content:center; }
#viewer img { max-width:100%; max-height:100%; object-fit:contain; }
#viewerSave { position:fixed; right:16px; bottom:calc(20px + env(safe-area-inset-bottom)); border:0; border-radius:18px; padding:9px 18px;
  background:rgba(255,255,255,.18); color:#fff; font-size:16px; font-weight:500; -webkit-backdrop-filter:blur(10px); backdrop-filter:blur(10px); }
#viewerSave:active { background:rgba(255,255,255,.3); }
/* A local picture the Mac could not show: which and why, and "Load again" (the Mac looks for it again). */
.md .nopic { display:flex; align-items:center; gap:10px; margin:8px 0; padding:8px 10px; border-radius:10px; background:var(--fill); color:var(--dim); font-size:14px; line-height:1.4; }
.md .nopic > div { flex:1; min-width:0; }
.md .nopic button { flex:none; border:0; background:none; color:var(--accent); font-size:14px; padding:6px 6px; border-radius:8px; }
.md .nopic button:active { background:var(--press); }
</style>
</head>
<body>
<div id="listView" class="view">
  <div class="bar" id="listBar">
    <button class="mid" id="listTitle"><b>AI Illuminati</b><small class="mac"></small></button>
    <button class="tool" id="usageTool" aria-haspopup="dialog"><svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4.2 17a9 9 0 1 1 15.6 0H4.2ZM12 14l4-5"/><circle cx="12" cy="14" r="1"/></svg></button>
    <button class="tool" id="updTool" aria-label="update"><svg width="21" height="21" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="9"/><path d="M12 7.5v8M8.5 12.5 12 16l3.5-3.5"/></svg></button>
    <div class="spacer"></div>
    <button class="tool" id="compose" aria-label="new chat"><svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M12 4H6a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-6"/><path d="M17.6 3.4a1.9 1.9 0 0 1 2.7 2.7L12 14.4l-3.6.9.9-3.6z"/></svg></button>
  </div>
  <div class="scroll" id="listScroll">
    <h1>AI Illuminati</h1>
    <div class="searchbox">
      <label class="field"><svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"><circle cx="10.5" cy="10.5" r="6.5"/><path d="m20 20-4.8-4.8"/></svg>
        <input id="q" type="search" enterkeyhint="search" autocomplete="off" autocorrect="off"><button class="clear hidden" id="qClear" aria-label="clear">✕</button></label>
      <button class="cancel hidden" id="qCancel"></button>
    </div>
    <a class="row updrow hidden" id="updRow" href="#update"><span class="mark"><span class="dot"></span></span><span class="name"><div id="updRowText"></div></span></a>
    <div id="pushSlot"></div>
    <div id="list"></div>
    <div id="toast" class="gone" role="status"><span id="toastText"></span><button id="toastUndo"></button></div>
  </div>
</div>
<div id="shade"></div>
<div id="chatView" class="view">
  <div class="bar" id="chatBar">
    <button class="back" id="back"><svg width="13" height="21" viewBox="0 0 13 21" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"><path d="M11 2 2.5 10.5 11 19"/></svg><span id="backText"></span></button>
    <div class="mid"><b id="chatTitle"></b><small id="chatSub"></small></div>
    <div class="spacer"></div>
    <button class="tool hidden" id="boardTool" aria-expanded="false"><svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><rect x="3.5" y="4" width="17" height="16" rx="2.5"/><path d="M3.5 9h17M9 9v11"/></svg></button>
    <button class="tool hidden" id="activityTool" aria-haspopup="dialog"><svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/></svg></button>
    <button class="tool hidden" id="notesTool" aria-haspopup="dialog"><svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><rect x="4.5" y="3" width="15" height="18" rx="2.5"/><path d="M8.5 8h7M8.5 12h7M8.5 16h4"/></svg></button>
  </div>
  <div id="boardPanel" class="hidden"><div id="boardTabs" role="tablist" hidden><button role="tab" data-tab="routines" id="boardTabR" aria-controls="boardRoutines"></button><button role="tab" data-tab="engines" id="boardTabE" aria-controls="boardEngines"></button><button role="tab" data-tab="board" id="boardTabB" aria-controls="boardText"></button></div>
    <b id="boardTitle"></b><section id="boardRoutines" role="tabpanel" aria-labelledby="boardTabR"></section><section id="boardEngines" role="tabpanel" aria-labelledby="boardTabE"></section><div id="boardText" role="tabpanel" aria-labelledby="boardTabB"></div></div>
  <div id="plan" class="hidden"></div>
  <div class="scroll" id="chatScroll"><div id="turns"></div><div id="approvals"></div></div>
  <footer id="footer">
    <button id="toBottom" class="gone" aria-label="bottom"><svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"><path d="M12 4v16M5 13l7 7 7-7"/></svg></button>
    <button id="stepStop" class="hidden" type="button"></button>
    <div class="readonly hidden" id="readOnly"></div>
    <div class="picker hidden" id="picker" role="listbox"></div>
    <div class="picker hidden" id="chipMenu" role="listbox"></div>
    <div class="queuebar hidden" id="queueBar"><span id="queueText"></span><button id="sendNow"></button></div>
    <div class="box" id="box">
      <div id="thumbs"></div>
      <div id="replyBar"></div>
      <textarea id="text" rows="1"></textarea>
      <div class="boxrow">
        <button class="round" id="pick" aria-label="photo"><svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round"><path d="M12 5v14M5 12h14"/></svg></button>
        <span class="hint" id="hint"></span>
        <div id="chips" class="hidden"></div>
        <div class="spacer"></div>
        <button class="round hidden" id="stop"><svg width="12" height="12" viewBox="0 0 12 12" aria-hidden="true"><rect x="1" y="1" width="10" height="10" rx="2" fill="currentColor"/></svg></button>
        <button class="round" id="send" aria-label="send" disabled><svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"><path d="M12 20V4M5 11l7-7 7 7"/></svg></button>
      </div>
    </div>
    <input type="file" id="file" accept="image/*" multiple class="hidden">
  </footer>
  <div id="dropZone" class="hidden"><div class="dropCard">
    <svg width="44" height="36" viewBox="0 0 44 36" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linejoin="round"><rect x="2" y="2" width="40" height="32" rx="6"/><circle cx="13" cy="12" r="3.5" fill="currentColor" stroke="none"/><path d="M4 31l12-12 9 8 6-5 10 9"/></svg>
    <b id="dropTitle"></b><small id="dropSub"></small>
  </div></div>
</div>
<div id="sheetShade"></div>
<div id="sheet" role="dialog" aria-modal="true" aria-hidden="true"><div class="grab"></div><div id="sheetBody"></div></div>
<div id="notesShade"></div>
<aside id="notes" aria-hidden="true">
  <div class="nbar"><button id="notesBack" class="hidden"></button><b id="notesTitle"></b><span class="nstate" id="notesState"></span><div class="spacer"></div><button id="notesAdd">+</button><button id="notesDone"></button></div>
  <div id="notesList"></div>
  <div id="notesOne" class="hidden">
    <input id="noteTitle" autocomplete="off">
    <div class="nmeta" id="noteMeta"></div>
    <div id="noteLines"></div>
    <textarea id="notesText" class="hidden" autocomplete="off"></textarea>
    <div class="nrow"><button id="noteEdit"></button><button id="noteFinish"></button></div>
    <div id="noteHistory"></div>
  </div>
  <div class="nhint" id="notesHint"></div>
</aside>
<div id="viewer" class="hidden"><img alt=""><button id="viewerSave"></button></div>
<dialog id="usagePanel" aria-labelledby="usageTitle">
  <div class="usageHead"><h2 id="usageTitle"></h2><button id="usageClose" autofocus></button></div>
  <div id="usageAccounts"></div>
  <p id="usageStatus" role="status"></p>
  <div class="usageFoot"><span id="usageAge"></span><button id="usageRefresh"></button></div>
</dialog>
<script>
const S = __STRINGS__;
const params = new URLSearchParams(location.search);
if (params.get('k')) localStorage.setItem('k', params.get('k'));
const KEY = params.get('k') || localStorage.getItem('k') || '';
const $ = id => document.getElementById(id);
const standalone = navigator.standalone === true || matchMedia('(display-mode: standalone)').matches;
const ICON_COPY = '<svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"><rect x="8" y="8" width="12" height="12" rx="2.5"/><path d="M16 8V6a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h2"/></svg>';
const ICON_FOLDER = '<svg width="17" height="15" viewBox="0 0 24 20" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linejoin="round"><path d="M2 4.5A2.5 2.5 0 0 1 4.5 2h4.2l2.3 2.6h8.5A2.5 2.5 0 0 1 22 7.1v8.4a2.5 2.5 0 0 1-2.5 2.5h-15A2.5 2.5 0 0 1 2 15.5z"/></svg>';
const ICON_CHEV = '<svg class="chev" width="10" height="10" viewBox="0 0 10 10" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="m2 3.5 3 3 3-3"/></svg>';
const ICON_INFO = '<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round"><circle cx="12" cy="12" r="9"/><path d="M12 11v5.5"/><circle cx="12" cy="7.6" r=".6" fill="currentColor"/></svg>';
const ICON_DOC = '<svg width="14" height="16" viewBox="0 0 20 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linejoin="round"><path d="M3 3.5A1.5 1.5 0 0 1 4.5 2H13l5 5v13.5a1.5 1.5 0 0 1-1.5 1.5h-12A1.5 1.5 0 0 1 3 20.5z"/><path d="M13 2v5h5"/></svg>';
const ICON_CHECK = '<svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><path d="m5 12.5 4.5 4.5L19 7.5"/></svg>';
const ICON_PERSON = '<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><circle cx="12" cy="8" r="4"/><path d="M4.5 20.5a7.5 7.5 0 0 1 15 0"/></svg>';
const ICON_CPU = '<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><rect x="6" y="6" width="12" height="12" rx="2"/><path d="M9.5 2.5v3.5M14.5 2.5v3.5M9.5 18v3.5M14.5 18v3.5M2.5 9.5H6M2.5 14.5H6M18 9.5h3.5M18 14.5h3.5"/></svg>';
const ICON_BRAIN = '<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 4.5a3.5 3.5 0 0 0-6.6 1.6A3.5 3.5 0 0 0 4 12a3.5 3.5 0 0 0 2.5 5.4A3 3 0 0 0 12 19.5zM12 4.5a3.5 3.5 0 0 1 6.6 1.6A3.5 3.5 0 0 1 20 12a3.5 3.5 0 0 1-2.5 5.4A3 3 0 0 1 12 19.5z"/></svg>';
const ICON_NEW = '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><path d="M12 4H6a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-6"/><path d="M17.6 3.4a1.9 1.9 0 0 1 2.7 2.7L12 14.4l-3.6.9.9-3.6z"/></svg>';

// current: what the chat screen shows ('<id>' or 'new:<project>'), null on the list. chatId: the chat's id once it exists.
const drafts = {}, cache = {}, titles = {}, projects = {};
let current = null, chatId = null, newProject = null, opened = false, timer = null, lastList = '', lastChat = '', photos = [], sending = false;
let navAnimate = false, pushed = false, searching = false, searchTimer = null, jump = null;
// Folds are the Mac sidebar's (each section and folder carries "fold" and "folded"; POST /api/fold), so Safari, the
// Home Screen app and another Mac's panel agree. A tap shows at once and holds until the Mac has it.
const foldWant = {}, foldTurn = {};
function isFolded(key, server) { return key in foldWant ? foldWant[key] : !!server; }
localStorage.removeItem('folded');   // this browser's own folds from before
const limits = {};   // lists lengthened with "Show more", like the Mac sidebar: in memory only, a reload starts short
function listPath() {
  return '/api/chats' + Object.keys(limits).map((k, i) => (i ? '&' : '?') + 'n.' + encodeURIComponent(k) + '=' + limits[k]).join('');
}
// "Show more (n)" under a shortened list, and "Show less" once it was lengthened.
function moreRow(m, label) {
  if (!m) return '';
  const expanded = (limits[m.key] || m.page) > m.page;
  if (!m.hidden && !expanded) return '';
  return '<div class="more" data-key="' + esc(m.key) + '" data-page="' + m.page + '" data-step="' + (m.step || m.page) + '">' +
    (m.hidden ? '<button data-more="1">' + esc(!expanded && label ? label : S.showMore.replace('{n}', m.hidden)) + '</button>' : '') +
    (expanded ? '<button data-less="1">' + esc(S.showLess) + '</button>' : '') + '</div>';
}

function esc(s) { return String(s).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c])); }
// The same content gives the same text whatever order its keys came in: what "did it change" is compared with.
function stable(v) {
  return JSON.stringify(v, (k, x) => x && typeof x === 'object' && !Array.isArray(x)
    ? Object.fromEntries(Object.keys(x).sort().map(n => [n, x[n]])) : x);
}
function withKey(url) { return url + (url.includes('?') ? '&' : '?') + 'k=' + encodeURIComponent(KEY); }
// A picture in the chat: the Mac's small JPEG (tens of KB instead of a 1 MB PNG over a slow link); the big view and Save
// take the original. `r=`: a retry after a failed load, which the browser would not fetch again under the same address.
function picSrc(url) { return withKey(url + (url.includes('?') ? '&' : '?') + 'w=768'); }
function picFull(src) { const u = new URL(src, location.href); u.searchParams.delete('w'); u.searchParams.delete('r'); return u.href; }
function picKey(i) { return (i.getAttribute('src') || '').replace(/&r=\d+$/, ''); }
// A picture cut off (the link dropped, the Mac busy) loads again by itself twice, then waits for a tap.
function picRetry(i, again) {
  const tries = again ? 0 : +(i.dataset.tries || 0);
  if (tries >= 2) { i.classList.add('broken'); i.alt = S.tapRetry; return; }
  i.dataset.tries = tries + 1;
  i.classList.remove('broken');
  setTimeout(() => { if (i.isConnected) i.src = picKey(i) + '&r=' + Date.now(); }, again ? 0 : 3000 * (tries + 1));
}
document.addEventListener('error', e => { const i = e.target; if (i.tagName === 'IMG' && i.closest('.pics')) picRetry(i); }, true);
document.addEventListener('load', e => { const i = e.target; if (i.tagName === 'IMG' && i.classList.contains('broken')) { i.classList.remove('broken'); i.alt = ''; } }, true);
function colorStyle(c) { return c && c.length === 2 ? ' style="--cl:' + esc(c[0]) + ';--cd:' + esc(c[1]) + '"' : ''; }
// `timeout` (ms): a request left hanging (the Mac restarting) fails instead of stopping the polling.
// A GET sends back the last answer's ETag: unchanged, the Mac answers an empty 304 and the last answer is used again,
// so the 1.5 s polling does not fetch and parse the whole chat each time.
const lastGet = new Map();
async function api(path, body, timeout) {
  const options = body === undefined ? { headers: { 'X-Remote-Key': KEY }, cache: 'no-store' }
    : { method: 'POST', headers: { 'X-Remote-Key': KEY, 'Content-Type': 'application/json' }, body: JSON.stringify(body) };
  // Permission reads depend on the paired key. Never reuse a chat-key-only cached answer.
  const permission = path === '/api/perm' || path === '/api/perm/unpair';
  if (permission || path === '/api/perm/pair') options.redirect = 'error';
  if (permission) {
    const key = localStorage.getItem('permKey');
    if (key) options.headers['x-perm-key'] = key;
  }
  const before = !permission && body === undefined && lastGet.get(path);
  if (before) options.headers['If-None-Match'] = before.tag;
  const abort = timeout ? new AbortController() : null, timer = abort && setTimeout(() => abort.abort(), timeout);
  if (abort) options.signal = abort.signal;
  const r = await fetch(path, options).finally(() => clearTimeout(timer));
  if (r.status === 304 && before) return before.data;
  const data = await r.json().catch(() => ({}));
  if (!r.ok) { const error = new Error(data.error || r.status); error.status = r.status; error.data = data; throw error; }
  const tag = !permission && body === undefined && r.headers.get('ETag');
  if (tag) {
    lastGet.delete(path); lastGet.set(path, { tag, data });
    if (lastGet.size > 30) lastGet.delete(lastGet.keys().next().value);   // the oldest chat first
  }
  return data;
}

// Markdown as the Mac draws it: headings, lists, quotes, tables, code blocks (with Copy), links, bold, italic, code.
function inline(s) {
  const codes = [];
  let out = esc(s).replace(/`([^`\n]+)`/g, (_, c) => { codes.push(c); return '\u0000' + (codes.length - 1) + '\u0000'; });
  out = out.replace(/\[([^\]\n]*)\]\(#file:([0-9a-f]{24})(?::([A-Z0-9]{1,5}))?\)/g,
      (_, t, id, k) => '<a href="#" class="flink" data-file="' + id + '">' + t + (k ? '<span class="fbadge">' + k + '</span>' : '') + '</a>')
    .replace(/\[([^\]\n]+)\]\((https?:\/\/[^\s)]+)\)/g, '<a href="$2" target="_blank" rel="noopener">$1</a>')
    .replace(/(^|[\s(])(https?:\/\/[^\s<]*[^\s<.,;:!?)'"])/g, '$1<a href="$2" target="_blank" rel="noopener">$2</a>')
    .replace(/\*\*([^*\n]+)\*\*/g, '<b>$1</b>').replace(/__([^_\n]+)__/g, '<b>$1</b>')
    .replace(/(^|[^*\w])\*([^*\s][^*\n]*?)\*(?!\*)/g, '$1<i>$2</i>').replace(/~~([^~\n]+)~~/g, '<s>$1</s>');
  return out.replace(/\u0000(\d+)\u0000/g, (_, i) => '<code>' + codes[+i] + '</code>');
}
const FENCE = /^\s*(`{3,}(?=[^`]*$)|~{3,})(.*)$/, PROSE = ['text', 'txt', 'plain', 'plaintext'], HEAD = /^(#{1,6})\s+(.*)$/, RULE = /^\s*([-*_])(\s*\1){2,}\s*$/, ITEM = /^(\s*)([-*+]|\d+[.)])\s+(.*)$/,
  QUOTE = /^\s*>/, TROW = /^\s*\|.*\|\s*$/, TSEP = /^\s*\|?\s*:?-{2,}/,
  PICS = /^[ \t]*(?:\[(?:그림|Picture) \d+\][ \t]*)+$/, PIC = /\[(?:그림|Picture) (\d+)\]/g;
function startsBlock(l, next) { return FENCE.test(l) || HEAD.test(l) || RULE.test(l) || ITEM.test(l) || QUOTE.test(l) || PICS.test(l) || missingLine(l) || (TROW.test(l) && TSEP.test(next || '')); }
// Image links as the Mac reads them (Pictures.fileImages): a path in < >, a path with spaces up to its .png/.jpg… ending, or
// one without spaces; the title is the reason the Mac could not show it.
const IMGLINK = /!\[([^\]\n]*)\]\((?:<([^>\n]+)>|([^<>\[\]\n]*?\.[A-Za-z][A-Za-z0-9]{1,4})|([^)\s]+))(?:[ \t]+"([^"\n]*)")?\)/g;
function localImage(p) { const l = p.toLowerCase(); return l.startsWith('file://') || !(p.includes('://') || l.startsWith('data:')); }
// A line of only local image links: the Mac could not show them (else they would be [Picture N]). Web images stay text.
function missingLine(l) {
  const t = l.trim();
  if (!t.startsWith('![') || !t.endsWith(')')) return null;
  const found = [...t.matchAll(IMGLINK)];
  if (!found.length || t.replace(IMGLINK, '').trim() || !found.every(m => localImage(m[2] || m[3] || m[4]))) return null;
  return found.map(m => { let p = m[2] || m[3] || m[4]; try { p = decodeURIComponent(p); } catch (e) {} return { name: p.split('/').pop(), why: m[5] }; });
}
function missingHtml(list) {
  return '<div class="nopic"><div>' + list.map(x => esc(S.noPicture + x.name + (x.why ? ' — ' + x.why : ''))).join('<br>') +
    '</div><button class="reload">' + esc(S.reloadPicture) + '</button></div>';
}
// A line of only [Picture N] markers is where those pictures go (places: N → link), side by side as on the Mac;
// a marker whose picture is not here stays as written. A marker inside a sentence stays text.
function pictureLine(l, places, made) {
  const found = [...l.matchAll(PIC)].map(m => ({ link: places[m[1]], marker: m[0] }));
  if (!found.some(f => f.link)) return '<p>' + esc(l.trim()) + '</p>';
  return '<div class="pics inline' + (found.length > 1 ? ' pair' : '') + '">' + found.map(f => f.link
    ? '<img src="' + esc(picSrc(f.link)) + '" loading="lazy" alt="' + esc(f.marker) + '">' : '<span>' + esc(f.marker) + '</span>').join('') + '</div>' +
    found.map(f => madeLine(made, f.link)).join('');
}
// Under a picture drawn on the Mac: what it used ("1024×576 · 8 step · seed 42 · 41초") and Copy, the /draw text that
// draws it again (RemoteChats' "made").
function madeLine(made, link) {
  const m = made && link && made[link];
  return m ? '<div class="made"><span>' + esc(m.line) + '</span><button class="mcopy" data-copy="' + esc(m.command) + '">' + esc(S.copy) + '</button></div>' : '';
}
// A fenced block's card: the inside, as written, is what Copy and Share take. `ready` false: still being written.
// A block over 30 lines folds; one opened stays open when the chat redraws.
const openCodes = new Set();
function codeHtml(kind, label, body, ready) {
  const prose = PROSE.includes(kind), count = body.split('\n').length, long = count > 30, key = kind + '\u0001' + label + '\u0001' + body.slice(0, 120);
  const off = ready ? '' : ' disabled';
  return '<div class="code' + (prose ? ' text' : '') + (long ? ' long' : '') + (long && openCodes.has(key) ? ' open' : '') + '" data-copy="' + esc(body) + '" data-key="' + esc(key) + '">' +
    '<div class="chead"><span>' + esc(label || (prose ? S.textBlock : kind || S.codeBlock)) + '</span>' +
    (prose && navigator.share ? '<button class="cshare"' + off + '>' + esc(S.share) + '</button>' : '') +
    '<button class="ccopy"' + off + '>' + esc(S.copy) + '</button></div><pre><code>' + esc(body) + '</code></pre>' +
    (long ? '<button class="cmore" data-n="' + count + '">' + esc(openCodes.has(key) ? S.fold : S.expand.replace('{n}', count)) + '</button>' : '') + '</div>';
}
function markdown(text, places, writing, made) {
  places = places || {};
  const lines = String(text).replace(/\r/g, '').split('\n');
  let html = '', i = 0, m;
  const cells = r => r.trim().replace(/^\||\|$/g, '').split('|').map(c => c.trim());
  while (i < lines.length) {
    const l = lines[i];
    if (!l.trim()) { i++; continue; }
    if ((m = l.match(FENCE))) {
      // Closed only by a line of the same mark, at least as long (as the Mac's ChatMarkdown.blocks).
      const mark = m[1], info = m[2].trim(), kind = info.split(/\s/)[0], code = [];
      let closed = false; i++;
      while (i < lines.length) {
        const t = lines[i].trim(); i++;
        if (t.startsWith(mark) && [...t].every(c => c === mark[0])) { closed = true; break; }
        code.push(lines[i - 1]);
      }
      html += codeHtml(kind.toLowerCase(), info.slice(kind.length).trim(), code.join('\n'), closed || !writing);
    } else if ((m = l.match(HEAD))) {
      const n = Math.min(4, m[1].length); html += '<h' + n + '>' + inline(m[2]) + '</h' + n + '>'; i++;
    } else if (RULE.test(l)) { html += '<hr>'; i++;
    } else if (PICS.test(l)) { html += pictureLine(l, places, made); i++;
    } else if ((m = missingLine(l))) { html += missingHtml(m); i++;
    } else if (TROW.test(l) && TSEP.test(lines[i + 1] || '')) {
      const rows = []; while (i < lines.length && TROW.test(lines[i])) rows.push(lines[i++]);
      html += '<div class="tablewrap"><table><thead><tr>' + cells(rows[0]).map(c => '<th>' + inline(c) + '</th>').join('') + '</tr></thead><tbody>' +
        rows.slice(2).map(r => '<tr>' + cells(r).map(c => '<td>' + inline(c) + '</td>').join('') + '</tr>').join('') + '</tbody></table></div>';
    } else if (QUOTE.test(l)) {
      const q = []; while (i < lines.length && QUOTE.test(lines[i])) q.push(lines[i++].replace(/^\s*>\s?/, ''));
      html += '<blockquote>' + markdown(q.join('\n'), places, writing, made) + '</blockquote>';
    } else if (ITEM.test(l)) {
      const items = [];
      while (i < lines.length) {
        const mm = lines[i].match(ITEM);
        if (mm) { items.push({ lvl: Math.min(3, Math.floor(mm[1].length / 2)), mark: /\d/.test(mm[2]) ? mm[2].replace(')', '.') : '•', text: mm[3] }); i++; }
        else if (items.length && /^\s{2,}\S/.test(lines[i]) && !FENCE.test(lines[i])) { items[items.length - 1].text += '\n' + lines[i++].trim(); }
        else break;
      }
      html += '<div class="list">' + items.map(it => '<div class="li" style="--lvl:' + it.lvl + '"><span class="mk">' + esc(it.mark) + '</span><div>' +
        it.text.split('\n').map(inline).join('<br>') + '</div></div>').join('') + '</div>';
    } else {
      const p = [lines[i++]];
      while (i < lines.length && lines[i].trim() && !startsBlock(lines[i], lines[i + 1])) p.push(lines[i++]);
      html += '<p>' + p.map(inline).join('<br>') + '</p>';
    }
  }
  return html;
}

// Screens: the chat slides in from the right for our own taps and swipes. Safari's own back swipe has already moved
// the page, so a hash change we did not make switches at once instead of sliding a second time.
function setOpen(open, animate) {
  const b = document.body;
  if (!animate) b.classList.add('instant');
  b.classList.toggle('open', open);
  $('listView').setAttribute('aria-hidden', open ? 'true' : 'false');
  if (!animate) requestAnimationFrame(() => requestAnimationFrame(() => b.classList.remove('instant')));
}
function go(hash) { navAnimate = true; pushed = true; location.hash = hash; }
function back() {
  const step = chatId && cache[chatId];
  if (step && step.step && step.parent) { switchChat('#c=' + encodeURIComponent(step.parent)); return; }
  if (current === 'perm' && permAI !== null) { permDetail(null); return; }
  setOpen(false, true);
  navAnimate = true;
  if (pushed) { pushed = false; history.back(); }
  else { history.replaceState(null, '', location.pathname + location.search); route(); }
}
function showComposer() {
    $('box').classList.remove('hidden');
    grow();   // Measure only when visible, including after leaving the update screen.
}
function route() {
  // A notification's #inbox: the list, whose top is the inbox.
  if (location.hash === '#inbox') { history.replaceState(null, '', location.pathname + location.search); $('listScroll').scrollTop = 0; }
  const h = location.hash;
  let m, id = null, room = null, project = null, isNew = false;
  const isUpdate = h === '#update', isPerm = h === '#perm';
  const isAssistant = h === '#assistant';
  let info = null;
  if ((m = h.match(/^#c=([^&]+)(?:&room=(.+))?$/))) {
    id = decodeURIComponent(m[1]);
    if (m[2]) room = decodeURIComponent(m[2]);
  }
  else if ((m = h.match(/^#info=(.+)$/))) info = decodeURIComponent(m[1]);
  else if ((m = h.match(/^#new(?:=(.*))?$/))) { isNew = true; project = m[1] ? decodeURIComponent(m[1]) : null; }
  const key = isPerm ? 'perm' : isAssistant ? 'assistant' : isUpdate ? 'update' : info !== null ? 'info:' + info : id || (isNew ? 'new:' + (project || '') : null);
  const animate = navAnimate; navAnimate = false;
  if (current !== null) { drafts[current] = $('text').value; draftPicked[current] = picked; }
  if (!key) pushed = false;
  if (key !== current && (isPerm || current === 'perm')) {
    if (sheetOpen) sheetShow(false);
    $('chatScroll').classList.toggle('permissions', isPerm);
    $('backText').textContent = S.list;
    permRequest++; permBusy = false; permAI = null; permRecent = false;
    perm = null; permOffline = ''; permNotice = '';
  }
  if (key !== current) { notesLeave(); if (opinion) sheetShow(false); goalFrom(null); ordersFrom(null); planFrom(null); }
  if (key && key !== current) {
    chatId = id; newProject = project; opened = false; lastChat = ''; photos = []; renderThumbs();
    $('text').value = drafts[key] || ''; picked = draftPicked[key] || []; drawReset(); menuClose(); setPicks(null); setConfig(null, false); toastHide();
    $('turns').innerHTML = ''; $('approvals').innerHTML = ''; $('approvals')._sig = '';   // else the same cards are not drawn again
    const known = id ? titles[id] : null;
    $('chatTitle').textContent = id ? (known ? known.title : '') : S.newChat;
    $('chatSub').textContent = chatSub(id ? (known && known.detail || '') : (project && projects[project] || ''));
    $('footer').classList.remove('hidden'); $('readOnly').classList.add('hidden');
    if (id) $('box').classList.add('hidden'); else showComposer();   // Wait for readOnly before offering input.
    $('hint').textContent = ''; $('stop').classList.add('hidden'); $('queueBar').classList.add('hidden');
    if (id && cache[id]) renderChat(cache[id], true);
    else if (!id) $('turns').innerHTML = '<div class="note">' + esc(S.askAnything) + '</div>';
    $('pick').hidden = false;
    $('boardTool').classList.add('hidden'); boardShow(false); $('activityTool').classList.add('hidden'); subTap(false);
    if (isAssistant) { lastAssistant = ''; $('turns').innerHTML = ''; $('chatTitle').textContent = S.assistant; }
    if (isNew) loadComposer(key);
    $('chatScroll').scrollTop = 1e9;
    if (isNew) setTimeout(() => $('text').focus(), animate ? 380 : 0);
    if (isPerm) {
      $('turns').innerHTML = '<div id="perm"></div>'; $('footer').classList.add('hidden');
      $('chatScroll').scrollTop = 0; renderPerm();
    }
    if (isUpdate) { $('turns')._upd = ''; $('footer').classList.add('hidden'); $('chatTitle').textContent = S.update; $('chatSub').textContent = ''; renderUpdate(); }
    if (info !== null) {
      infoId = info; lastInfo = ''; $('footer').classList.add('hidden'); $('turns').innerHTML = '';
      $('chatTitle').textContent = projects[info] || ''; $('chatSub').textContent = chatSub(S.projectInfo); $('chatScroll').scrollTop = 0;
    }
  }
  if (key !== current) { clearReturn(); clearGesture(); }
  current = key; drawReplyBar();
  if (!key) { chatId = null; document.activeElement && document.activeElement.blur && document.activeElement.blur(); }
  setOpen(!!key, animate);
  poll();
  if (room) {
    // The sheet belongs to its coordinator. Closing it leaves a normal chat URL.
    history.replaceState(null, '', '#c=' + encodeURIComponent(id));
    openRoomSheet(room, titles[room]?.title);
  }
}
function poll() {
  clearTimeout(timer);
  if (document.hidden) return;
  const onInfo = !!current && current.startsWith('info:');
  const work = current === 'perm' ? loadPerm() : current === 'assistant' ? loadAssistant() : current === 'update' ? loadUpdate() : onInfo ? loadInfo() : chatId && current ? loadChat() : !current ? loadList() : Promise.resolve();
  work.finally(() => { timer = setTimeout(poll, current === 'update' || current === 'perm' ? 2000 : onInfo ? 5000 : current ? 1500 : 4000); });
}

// The list, in the Mac sidebar's sections; a project's chats fold under its row (remembered on this phone).
const openChildren = new Set();
function stepDot(s) {
  return '<span class="stepDot ' + esc(s.state || '') + '" role="img" aria-label="' + esc(s.label || s.step || '') + '"></span>';
}
function chatRow(c, child) {
  titles[c.id] = { title: c.title, detail: c.detail || '' };
  const mark = c.step ? stepDot(c) : c.working ? '<span class="ring"' + colorStyle(c.color) + '></span>'
    : c.failed ? '<span class="unread-warning" role="img" aria-label="' + esc(S.unreadFailed) + '">⚠︎</span>'
    : c.unread ? '<span class="dot"></span>' : '';
  const sub = c.subtitle || c.detail || c.activity || '';
  const hash = '#c=' + encodeURIComponent(c.roomParent || c.id) + (c.roomParent ? '&room=' + encodeURIComponent(c.id) : '');
  const row = '<a class="row' + (c.depth === 2 ? ' nested' : child || c.depth ? ' child' : '') + '" href="' + hash + '" data-id="' + esc(c.id) + '"><span class="mark">' + mark + '</span>' +
    '<span class="name"><div>' + esc(c.title) + '</div>' + (sub ? '<div class="sub">' + esc(sub) + '</div>' : '') +
    (c.merge && c.merge.line ? '<div class="sub">⇄ ' + esc(c.merge.line) + '</div>' : '') + '</span>' +
    (c.progress ? '<span class="progressChip">' + esc(c.progress) + '</span>' : '') +
    (c.arrived && !c.subtitle ? '<span class="badge arrived" aria-label="' + esc(c.arrivedLabel || '') + '">' + esc(c.arrivedLabel || c.arrived) + '</span>' : '') +
    (c.approvals ? '<span class="badge">' + c.approvals + '</span>' : '') + '</a>';
  if (c.child) return row;
  // Swiped to the left: Rename, Pin, Delete, as the Mac's right-click menu (Delete waits while the chat answers, as there).
  const swipe = '<div class="swipe chat" data-chat="' + esc(c.id) + '"' + (c.pinned ? ' data-pinned="1"' : '') + (c.working ? ' data-working="1"' : '') + '><div class="act">' +
    (c.coordinator ? '' : '<button class="actbtn ren" type="button" data-do="rename">' + esc(S.rename) + '</button>') +
    '<button class="actbtn pin" type="button" data-do="pin">' + esc(c.pinned ? S.unpin : S.pin) + '</button>' +
    '<button class="actbtn del" type="button" data-do="delete"' + (c.working ? ' disabled' : '') + '>' + esc(S.delete) + '</button></div>' + row + '</div>';
  if (!c.childCount && !c.historyMore) return swipe;
  const expanded = openChildren.has(c.id);
  return '<div class="branch">' + swipe + '<button data-children="' + esc(c.id) + '" aria-expanded="' + expanded +
    '" aria-label="' + esc(S.childChats) + '"><b>›</b></button><div class="family' + (expanded ? '' : ' hidden') + '">' +
    c.children.map(r => chatRow(r, true)).join('') + moreRow(c.more) +
    (c.history || []).map(r => chatRow(r, true)).join('') + moreRow(c.historyMore, S.olderChats) + '</div></div>';
}
// The inbox's 🔴/🟡 (GET /api/chats "inbox"): a row opens its chat (the AI's request or TODO is answered there);
// A card's Allow buttons that also remember the answer ("For this chat", "Always in this project"), in their own row.
// Always Allow (an outside tool's rule) and Allow during this split (a sub-room's command) are such buttons too.
function decision(b) {
  if (b.dataset.always) return { allow: true, always: true };
  if (b.dataset.split) return { allow: true, split: true };
  return b.dataset.scope ? { allow: true, scope: b.dataset.scope } : { allow: b.dataset.allow === '1' };
}
// A waiting approval's card body, in the inbox and in its chat: a split's parts as a list, what it does (Details), then
// Deny / Allow and a row of the other Allow buttons.
function approvalBody(a, idAttr, openKey) {
  let out = '';
  if (a.plan) out += '<ol class="plan">' + a.plan.map(p => '<li><b>' + esc(p.name) + '</b> ' + esc(p.goal) + '<div class="sub">' + esc(p.owned) + '</div></li>').join('') + '</ol>' +
    (a.mine ? '<div class="sub">' + esc(S.mine + a.mine) + '</div>' : '');
  if (a.detail) out += '<details' + (openKey ? ' data-open="' + esc(openKey) + '"' + (inboxOpen.has(openKey) ? ' open' : '') : '') + '><summary>' + esc(S.details) + '</summary><pre>' + esc(a.detail) + '</pre></details>';
  out += '<div class="buttons"><button class="deny" ' + idAttr + ' data-allow="0">' + esc(a.denyLabel || S.deny) + '</button>' +
    '<button class="allow" ' + idAttr + ' data-allow="1">' + esc(a.allowLabel || S.allow) + '</button></div>';
  const more = (a.scopes || []).map(s => '<button class="scope" ' + idAttr + ' data-allow="1" data-scope="' + esc(s.scope) + '">' + esc(s.label) + '</button>')
    .concat(a.always ? ['<button class="scope" ' + idAttr + ' data-allow="1" data-always="1">' + esc(a.always) + '</button>'] : [])
    .concat(a.split ? ['<button class="scope" ' + idAttr + ' data-allow="1" data-split="1">' + esc(a.split) + '</button>'] : []);
  return out + (more.length ? '<div class="buttons">' + more.join('') + '</div>' : '');
}
// A TODO's question (why, each point with its choices: a tap adds "point → choice" to the answer box) or its result.
function todoBody(i) {
  const t = i.todo; let out = '';
  if (t.reason) out += '<div class="reason">' + esc(t.reason) + '</div>';
  if (t.parked) out += '<div class="sub warn">' + esc(S.parked) + '</div>';
  for (const q of t.items || []) {
    out += '<div class="qitem">• ' + esc(q.text) + '</div>';
    if (q.options && q.options.length) out += '<div class="opts">' + q.options.map(o => '<button data-opt="' + esc(i.id) + '" data-q="' + esc(q.text) + '" data-o="' + esc(o) + '">' +
      esc(o + (o === q.recommended ? S.recommended : '')) + '</button>').join('') + '</div>';
  }
  if (t.result) {
    const key = 'r.' + i.id;
    out += '<details class="result" data-open="' + esc(key) + '"' + (inboxOpen.has(key) ? ' open' : '') + '><summary>' + esc(S.result) + '</summary><pre>' + esc(t.result) + '</pre></details>';
  }
  if (t.assumptions) out += '<div class="sub">' + esc(S.assumed + t.assumptions) + '</div>';
  if (t.error) out += '<div class="sub warn">' + esc(t.error) + '</div>';
  return out;
}
// An item's buttons (POST /api/inbox/<id>/<do>), with an answer box when one of them sends text; what was typed is kept
// while the list redraws.
const inboxDrafts = {};
// In the sheet the rarer buttons that ask first (Stop, Done without answering, Discard) are small links under the two big ones.
function actionButton(i, a, cls) {
  return '<button class="' + cls + '" data-act="' + esc(a.do) + '" data-item="' + esc(i.id) + '"' + (a.text === 'required' ? ' data-need="1"' : '') +
    (a.confirm ? ' data-confirm="' + esc(a.confirm) + '"' : '') + '>' + esc(a.label) + '</button>';
}
function actionsBody(i) {
  const box = i.actions.some(a => a.text) ? '<textarea rows="2" data-text="' + esc(i.id) + '" placeholder="' + esc(i.placeholder || '') + '">' + esc(inboxDrafts[i.id] || '') + '</textarea>' : '';
  const big = i.actions.filter(a => !a.confirm), small = i.actions.filter(a => a.confirm);
  return box + (big.length ? '<div class="buttons acts">' + big.filter(a => !a.primary).concat(big.filter(a => a.primary)).map(a => actionButton(i, a, a.primary ? 'allow' : 'scope')).join('') + '</div>' : '') +
    (small.length ? '<div class="links">' + small.map(a => actionButton(i, a, 'link' + (a.do === 'cancel' || a.do === 'discard' ? ' danger' : ''))).join('') + '</div>' : '');
}
// An item's button, in the sheet or the list's one-tap button; the sheet closes once it went through.
async function inboxDo(b) {
  if ($('sheet').contains(b) && !sheetFresh()) return;
  const card = b.closest('.approval, .inrow'), id = b.dataset.item, box = card.querySelector('textarea[data-text]'), text = box ? box.value.trim() : '';
  if (b.dataset.need && !text) { if (box) box.focus(); return; }
  if (b.dataset.confirm && !confirm(b.dataset.confirm)) return;
  card.querySelectorAll('button').forEach(x => x.disabled = true);
  if (box) box.blur();   // a tapped button leaves the focus in the answer box (iOS, WebKit), and loadList skips a list being typed in
  try { await api('/api/inbox/' + encodeURIComponent(id) + '/' + encodeURIComponent(b.dataset.act), { text }); delete inboxDrafts[id]; sheetShow(false); }
  catch (err) { alert(err.message); card.querySelectorAll('button').forEach(x => x.disabled = false); }
  lastList = ''; loadList();
}
// a chat's approval has Deny / Allow under it, like its card. Open details stay open while the list redraws.
const inboxOpen = new Set();
// Each item is one line: its chat opens on a tap; on the right the one button used most. An approval and a TODO question
// open the sheet (Review, Answer: an approval is never allowed from the list, unseen); Done, Try again, Ask again and
// Continue go at once, the rest of the card in the sheet behind ⋯. Three items, red first, then "Show more". The title folds
// the inbox on this phone only (the Mac's panel stays); a new red item opens it once.
const INBOX_PAGE = 3;
let inboxItems = {}, inboxAll = false, inboxFolded = localStorage.getItem('inboxFolded') === '1';
function inboxMain(i) {
  if (i.approval) return { sheet: S.review };
  if (i.todo && i.todo.state !== 'review') return { sheet: S.answerIt };
  const acts = i.actions || [], a = acts.find(x => x.primary) || (acts.length === 1 ? acts[0] : null);
  if (!a) return null;
  return a.text === 'required' ? { sheet: a.label } : { act: a };
}
function inboxHasCard(i) { return !!(i.approval || i.todo || (i.actions && i.actions.length)); }
function inboxNewRed(items) {
  const reds = items.filter(i => i.level === 'red').map(i => i.id);
  let seen = null;
  try { seen = JSON.parse(localStorage.getItem('inboxRed') || 'null'); } catch (e) {}
  if (inboxFolded && Array.isArray(seen) && reds.some(id => !seen.includes(id))) { inboxFolded = false; localStorage.setItem('inboxFolded', '0'); }
  localStorage.setItem('inboxRed', JSON.stringify(reds));
}
function inboxRows(items) {
  items = items || [];
  inboxNewRed(items);
  inboxItems = {};
  if (!items.length) return '';
  const reds = items.filter(i => i.level === 'red').length, yellows = items.length - reds, f = inboxFolded ? ' folded' : '';
  const counts = '<span class="counts">' + (reds ? '<span><span class="dot red"></span>' + reds + '</span>' : '') +
    (yellows ? '<span><span class="dot yellow"></span>' + yellows + '</span>' : '') + '</span>';
  const shown = inboxAll ? items : items.slice(0, INBOX_PAGE), hidden = items.length - shown.length;
  return '<div class="section fold inboxhead' + f + '" data-inbox-fold="1" role="button" aria-expanded="' + !inboxFolded + '">' + esc(S.inbox) + ICON_CHEV + counts + '</div>' +
    '<div class="sbody' + f + '">' + shown.map(i => {
    inboxItems[i.id] = i;
    if (i.room) titles[i.room] = titles[i.room] || { title: i.name, detail: '' };
    const name = '<span class="mark"><span class="dot ' + (i.level === 'red' ? 'red' : 'yellow') + '"></span></span>' +
      '<span class="name"><div>' + esc(i.name) + '</div><div class="sub">' + esc([i.time, i.line].filter(Boolean).join(' · ')) + '</div></span>';
    if (i.dismiss && i.room) return '<div class="swipe" data-dismiss="' + esc(i.room) + '"><div class="act"><button class="actbtn" type="button">' + ICON_CHECK +
      esc(S.dismiss) + '</button></div><a class="row" href="#c=' + encodeURIComponent(i.room) + '" data-id="' + esc(i.room) + '">' + name + '</a></div>';
    const main = inboxMain(i), more = main && main.act && (i.todo || i.actions.length > 1);
    const button = !main ? '' : main.sheet ? '<button class="ibtn" type="button" data-sheet="' + esc(i.id) + '">' + esc(main.sheet) + '</button>'
      : actionButton(i, main.act, 'ibtn');
    // The name is a link (VoiceOver and the keyboard open the chat, or the sheet when there is no chat), the buttons beside it.
    const link = i.room ? '<a class="inlink" href="#c=' + encodeURIComponent(i.room) + '">' + name + '</a>'
      : inboxHasCard(i) ? '<a class="inlink" href="#" role="button" data-sheet="' + esc(i.id) + '">' + name + '</a>' : '<span class="inlink">' + name + '</span>';
    return '<div class="row inrow" data-item-row="' + esc(i.id) + '"' + (i.room ? ' data-id="' + esc(i.room) + '"' : '') + '>' + link + button +
      (more ? '<button class="imore" type="button" data-sheet="' + esc(i.id) + '" aria-label="' + esc(S.moreActions) + '">⋯</button>' : '') + '</div>';
  }).join('') + (hidden ? '<div class="more"><button data-inbox-more="1">' + esc(S.showMore.replace('{n}', hidden)) + '</button></div>'
    : inboxAll && items.length > INBOX_PAGE ? '<div class="more"><button data-inbox-less="1">' + esc(S.showLess) + '</button></div>' : '') + '</div>';
}
// The sheet: an inbox item's whole card as it was in the list (its question, result, details and every button), or a
// chat row's menu. It follows the list while open (an item answered on the Mac closes it), not while being typed in.
let sheetOpen = false, sheetItem = null, sheetText = '', sheetMenu = null, renaming = null, sheetStale = false, lastInbox = [];
// What the card shows, without the time left (it changes every minute and is no reason to redraw under the finger).
function sheetKey(i) { return stable(Object.assign({}, i, { time: null })); }
function sheetShow(on) {
  sheetOpen = on; document.body.classList.toggle('sheet', on);
  $('sheet').setAttribute('aria-hidden', on ? 'false' : 'true');
  if (on) return;
  sheetItem = null; sheetMenu = null; opinion = null; roomReset();
  if (document.activeElement && $('sheet').contains(document.activeElement)) document.activeElement.blur();
}
function inboxSheet(i) {
  if (sheetItem !== i.id && i.todo && i.todo.result) inboxOpen.add('r.' + i.id);   // ⋯ on a result is there to read it
  let body = '';
  if (i.approval) body = approvalBody(i, 'data-approve="' + esc(i.approval) + '"', i.approval);
  else {
    if (i.todo) body += todoBody(i);
    // Why it waits (a copy the Mac did not merge by itself: the test's last lines), folded like an approval's details.
    if (i.detail) body += '<details data-open="d.' + esc(i.id) + '"' + (inboxOpen.has('d.' + i.id) ? ' open' : '') + '><summary>' + esc(S.details) + '</summary><pre>' + esc(i.detail) + '</pre></details>';
    if (i.actions && i.actions.length) body += actionsBody(i);
  }
  sheetMenu = null; sheetItem = i.id; sheetText = sheetKey(i); sheetStale = false;
  $('sheetBody').innerHTML = '<h3>' + esc(i.name) + '</h3><div class="ssub' + (i.level === 'red' ? ' red' : '') + '">' + esc([i.line, i.time].filter(Boolean).join(' · ')) + '</div>' +
    '<div class="approval sheetcard">' + body + '</div>' +
    (i.room ? '<a class="openchat" href="#c=' + encodeURIComponent(i.room) + '" data-open-chat="' + esc(i.room) + '">' + esc(S.openChat) + '</a>' : '');
  if (!sheetOpen) $('sheet').scrollTop = 0;
  sheetShow(true);
}
function sheetFollow(items) {
  lastInbox = items || [];
  if (!sheetOpen || !sheetItem) return false;
  const i = lastInbox.find(x => x.id === sheetItem);
  if (!i) { sheetShow(false); return true; }
  if (sheetKey(i) === sheetText) return false;
  if (document.activeElement && $('sheet').contains(document.activeElement) && document.activeElement.matches('textarea')) { sheetStale = true; return false; }
  inboxSheet(i);
  return true;
}
// The card changed on the Mac while an answer was typed: redrawn once the box is left (after a tap on a button has gone
// through), and a button of the old card only redraws it, so nothing is sent to a TODO that moved on.
function sheetFresh() {
  if (!sheetStale) return true;
  const i = lastInbox.find(x => x.id === sheetItem);
  if (i && sheetKey(i) === sheetText) { sheetStale = false; return true; }
  if (document.activeElement && document.activeElement.blur) document.activeElement.blur();   // a tap leaves the focus in the box (iOS)
  if (i) inboxSheet(i); else sheetShow(false);
  return false;
}
$('sheet').addEventListener('focusout', () => { setTimeout(() => { if (sheetStale && !$('sheet').contains(document.activeElement)) sheetFollow(lastInbox); }, 400); });
$('list').addEventListener('toggle', e => {
  const d = e.target; if (!d.dataset || !d.dataset.open) return;
  d.open ? inboxOpen.add(d.dataset.open) : inboxOpen.delete(d.dataset.open);
}, true);
// This Mac's nickname from each answer (kept for the next start), so two Macs' pages are told apart: in the middle of the
// list's bar, first in the chat's small line.
let macName = localStorage.getItem('mac') || '';
function showMac(name) {
  if (typeof name !== 'string' || !name || name === macName && document.querySelector('.mac').textContent) return;
  macName = name; localStorage.setItem('mac', name);
  $('listTitle').setAttribute('aria-label', name + ' · ' + S.perm);
  document.querySelectorAll('.mac').forEach(e => { e.textContent = name; });
  if (current === 'perm') return;
  document.querySelectorAll('#chatSub').forEach(e => { e.textContent = chatSub(e._detail || ''); });
}
function chatSub(detail) { $('chatSub')._detail = detail; return [macName, detail].filter(Boolean).join(' · '); }
showMac(macName);
function renderList(data) {
  showMac(data.device);
  // The Home Screen icon's number follows the inbox while the page is open (an alert set it when it came).
  if (navigator.setAppBadge) { const n = (data.inbox || []).length; (n ? navigator.setAppBadge(n) : navigator.clearAppBadge()).catch(() => {}); }
  const assistant = data.assistant ? '<a class="row" href="#assistant"><span class="mark"></span><span class="name">' +
    esc(data.assistant) + '</span>' + (data.assistantUnread ? '<span class="badge">' + data.assistantUnread + '</span>' : '') + '</a>' : '';
  const top = assistant + inboxRows(data.inbox);
  sheetFollow(data.inbox);
  if (!data.sections.length && !top) { $('list').innerHTML = '<div class="note">' + esc(S.empty) + '</div>'; return; }
  $('list').innerHTML = top + data.sections.map(s => {
    const sf = s.fold && isFolded(s.fold, s.folded) ? ' folded' : '';
    let out = s.fold ? '<div class="section fold' + sf + '" data-fold="' + esc(s.fold) + '" role="button">' + esc(s.title) + ICON_CHEV + '</div><div class="sbody' + sf + '">'
      : '<div class="section">' + esc(s.title) + '</div>', open = false, folderMore = null;
    const close = () => { out += moreRow(folderMore) + '</div>'; open = false; folderMore = null; };
    for (const c of s.chats) {
      if (c.folder) {
        if (open) close();
        projects[c.project] = c.folder;
        const f = isFolded(c.fold, c.folded) ? ' folded' : '';
        out += '<div class="row folder' + f + '" data-fold="' + esc(c.fold) + '"><span class="mark">' + ICON_CHEV + '</span><span class="ficon">' + ICON_FOLDER + '</span>' +
          '<span class="name"><div>' + esc(c.folder) + (c.activity ? ' <span class="ring" role="img" aria-label="' + esc(c.activityAll || c.activity) + '"></span>' : '') + '</div>' +
          (c.activity ? '<div class="sub">' + esc(c.activityAll || c.activity) + '</div>' : '') + '</span>' + (c.approvals ? '<span class="badge">' + c.approvals + '</span>' : '') +
          '<button class="tool" data-info="' + esc(c.project) + '" aria-label="' + esc(S.projectInfo) + '">' + ICON_INFO + '</button>' +
          '<button class="tool" data-new="' + esc(c.project) + '" aria-label="' + esc(S.newIn) + '">' + ICON_NEW + '</button></div><div class="children' + f + '">';
        open = true; folderMore = c.more || null;
      } else {
        if (open && !c.depth) close();
        out += chatRow(c, open);
      }
    }
    if (open) close();
    return out + moreRow(s.more) + (s.fold ? '</div>' : '');
  }).join('');
}
async function loadList() {
  if (searching) return;
  if (!KEY) { $('list').innerHTML = '<div class="note">' + esc(S.noKey) + '</div>'; return; }
  loadUpdate();
  try {
    const data = await api(listPath());
    if (searching) return;
    const text = stable(data);
    // A row being swiped or held open is not redrawn under the finger, nor an answer box being typed in.
    if (text === lastList || swBusy() || renaming || (document.activeElement && document.activeElement.matches('#list textarea, #list input'))) return;
    lastList = text;
    renderList(data);
  } catch (e) {
    if (renaming) return;
    swOpen = null; sw = null;   // the rows go with the error, so polling must not wait for a swiped row that is gone
    $('list').innerHTML = '<div class="note">' + esc(String(e.message) === '401' ? S.noKey : (e.message || S.offline)) + '</div>'; lastList = ''; }
}
$('list').addEventListener('click', async e => {
  if (e.target.closest('a[href="#assistant"]')) { e.preventDefault(); go('#assistant'); return; }
  if (Date.now() - swAt < 400) { e.preventDefault(); return; }   // the end of a swipe is no tap
  const act = e.target.closest('.actbtn');
  if (act) {
    e.preventDefault();
    const box = act.closest('.swipe');
    if (act.dataset.do) chatAction(box.dataset.chat, act.dataset.do, box); else dismissRow(box);
    return;
  }
  if (swOpen) { e.preventDefault(); swClose(); return; }
  if (e.target.closest('input')) return;
  const button = e.target.closest('button[data-act]');
  if (button) { e.preventDefault(); inboxDo(button); return; }
  const sheet = e.target.closest('[data-sheet]');
  if (sheet) { e.preventDefault(); if (inboxItems[sheet.dataset.sheet]) inboxSheet(inboxItems[sheet.dataset.sheet]); return; }
  const inboxFold = e.target.closest('[data-inbox-fold]');
  if (inboxFold) {
    inboxFolded = !inboxFolded; localStorage.setItem('inboxFolded', inboxFolded ? '1' : '0');
    inboxFold.classList.toggle('folded', inboxFolded); inboxFold.nextElementSibling.classList.toggle('folded', inboxFolded);
    inboxFold.setAttribute('aria-expanded', String(!inboxFolded));
    return;
  }
  const inboxMore = e.target.closest('[data-inbox-more], [data-inbox-less]');
  if (inboxMore) { e.preventDefault(); inboxAll = !!inboxMore.dataset.inboxMore; lastList = ''; loadList(); return; }
  const irow = e.target.closest('.inrow');
  if (irow) {
    e.preventDefault();
    const i = inboxItems[irow.dataset.itemRow];
    if (irow.dataset.id) { irow.classList.add('pressed'); setTimeout(() => irow.classList.remove('pressed'), 400); jump = null; go('#c=' + encodeURIComponent(irow.dataset.id)); }
    else if (i && inboxHasCard(i)) inboxSheet(i);
    return;
  }
  const branch = e.target.closest('[data-children]');
  if (branch) {
    const id = branch.dataset.children, expand = !openChildren.has(id);
    if (expand) openChildren.add(id); else openChildren.delete(id);
    branch.setAttribute('aria-expanded', String(expand));
    branch.nextElementSibling.classList.toggle('hidden', !expand);
    return;
  }
  const more = e.target.closest('.more button');
  if (more) {
    e.preventDefault();
    // Starts at the Mac's firstPage ("page"); each "Show more" adds its morePage ("step").
    const box = more.parentElement, key = box.dataset.key, page = Number(box.dataset.page), step = Number(box.dataset.step) || page;
    if (more.dataset.more) limits[key] = Math.max(limits[key] || 0, page) + step; else delete limits[key];
    lastList = ''; loadList();
    return;
  }
  const about = e.target.closest('[data-info]');
  if (about) { e.preventDefault(); go('#info=' + encodeURIComponent(about.dataset.info)); return; }
  const add = e.target.closest('[data-new]');
  if (add) { e.preventDefault(); go('#new=' + encodeURIComponent(add.dataset.new)); return; }
  const fold = e.target.closest('[data-fold]');
  if (fold) {
    const key = fold.dataset.fold, now = !fold.classList.contains('folded'), turn = (foldTurn[key] || 0) + 1;
    foldWant[key] = now; foldTurn[key] = turn;
    fold.classList.toggle('folded', now); fold.nextElementSibling.classList.toggle('folded', now);
    api('/api/fold', { key, folded: now }).catch(() => {}).finally(() => { if (foldTurn[key] === turn) delete foldWant[key]; lastList = ''; loadList(); });
    return;
  }
  const row = e.target.closest('a.row'); if (!row) return;
  e.preventDefault();
  row.classList.add('pressed'); setTimeout(() => row.classList.remove('pressed'), 400);
  jump = row.dataset.turn ? { turn: row.dataset.turn, words: row.dataset.words || '' } : null;
  go(row.hash);
});
$('list').addEventListener('input', e => { const t = e.target.closest('textarea[data-text]'); if (t) inboxDrafts[t.dataset.text] = t.value; });
$('sheet').addEventListener('input', e => { const t = e.target.closest('textarea[data-text]'); if (t) inboxDrafts[t.dataset.text] = t.value; });
$('sheet').addEventListener('toggle', e => {
  const d = e.target; if (!d.dataset || !d.dataset.open) return;
  d.open ? inboxOpen.add(d.dataset.open) : inboxOpen.delete(d.dataset.open);
}, true);
$('sheetShade').addEventListener('click', () => sheetShow(false));
// A file link in an answer: the Mac reads it for this chat (RemoteFiles) and the sheet shows it read only: Markdown as
// text, a picture, a PDF's pages as pictures; other kinds are for the Mac. The chat stays where it was under the sheet.
let fileShown = null;
async function fileOpen(id) {
  const room = chatId; if (!room) return;
  const base = '/api/file/' + encodeURIComponent(room) + '/' + encodeURIComponent(id);
  fileShown = id;
  const head = name => '<div class="fhead"><div><h3>' + esc(name) + '</h3><div class="ssub">' + esc(S.fileReadOnly) + '</div></div>' +
    '<button class="fclose" type="button">' + esc(S.fileClose) + '</button></div>';
  $('sheetBody').innerHTML = head('…') + '<div class="fview"><p class="ssub">' + esc(S.reloading) + '</p></div>';
  $('sheet').scrollTop = 0; sheetShow(true);
  let body = '';
  try {
    const f = await api(base);
    if (fileShown !== id) return;
    if (f.kind === 'md') body = (f.cut ? '<p class="ssub">' + esc(S.fileCut) + '</p>' : '') + '<div class="md">' + markdown(f.text || '') + '</div>';
    else if (f.kind === 'text') body = '<pre>' + esc(f.text || '') + '</pre>';
    else if (f.kind === 'image') body = '<img src="' + esc(withKey(base + '/raw')) + '" alt="' + esc(f.name) + '">';
    else if (f.kind === 'pdf') for (let n = 1; n <= Math.min(f.pages || 0, 60); n++) {
      body += '<img loading="lazy" src="' + esc(withKey(base + '/raw?page=' + n)) + '" alt="' + esc(S.filePage.replace('{n}', n)) + '"><div class="fpage">' + esc(S.filePage.replace('{n}', n) + ' / ' + f.pages) + '</div>';
    }
    else body = '<p class="ssub">' + esc(S.fileOnMac) + '</p>';
    $('sheetBody').innerHTML = head(f.name) + '<div class="fview">' + body + '</div>';
  } catch (e) {
    if (fileShown === id) $('sheetBody').innerHTML = head('') + '<div class="fview"><p class="ssub">' + esc(S.fileGone) + '</p></div>';
  }
}
document.addEventListener('click', e => {
  const link = e.target.closest('a.flink');
  if (link) { e.preventDefault(); e.stopPropagation(); fileOpen(link.dataset.file); return; }
  if (e.target.closest('#sheet .fclose')) { fileShown = null; sheetShow(false); }
}, true);
$('sheet').addEventListener('click', async e => {
  const open = e.target.closest('[data-open-chat]');
  if (open) { e.preventDefault(); sheetShow(false); jump = null; go('#c=' + encodeURIComponent(open.dataset.openChat)); return; }
  const item = e.target.closest('[data-menu]');
  if (item) { e.preventDefault(); const m = sheetMenu; sheetShow(false); if (m && item.dataset.menu) chatAction(m.id, item.dataset.menu, m.box); return; }
  const button = e.target.closest('button[data-act]');
  if (button) { e.preventDefault(); inboxDo(button); return; }
  const opt = e.target.closest('button[data-opt]');
  if (opt) {
    e.preventDefault();
    const box = $('sheet').querySelector('textarea[data-text="' + CSS.escape(opt.dataset.opt) + '"]');
    if (box) { box.value = (box.value ? box.value + '\n' : '') + opt.dataset.q + ' → ' + opt.dataset.o; inboxDrafts[opt.dataset.opt] = box.value; }
    return;
  }
  const decide = e.target.closest('button[data-approve]');
  if (decide) {
    e.preventDefault();
    if (!sheetFresh()) return;
    const card = decide.closest('.approval');
    card.querySelectorAll('button').forEach(x => x.disabled = true);
    try { await api('/api/approval/' + encodeURIComponent(decide.dataset.approve), decision(decide)); sheetShow(false); }
    catch (err) { alert(err.message); card.querySelectorAll('button').forEach(x => x.disabled = false); }
    lastList = ''; loadList();
  }
});

// A chat row's Rename (its name becomes a field in place, all of it selected; Return or leaving the field saves, Esc keeps
// the old name), Pin or Unpin, and Delete after the Mac's question (POST /api/chat/<id>/rename, /pin, /delete).
async function chatAction(id, what, box) {
  if (!box || !box.isConnected) box = $('list').querySelector('.swipe.chat[data-chat="' + CSS.escape(id) + '"]');
  if (!box) return;
  if (what === 'rename') { if (swOpen === box) swOpen = null; swSet(box, 0, false); startRename(box); return; }
  swClose();
  if (what === 'delete' && (box.dataset.working || !confirm(S.deleteAsk.replace('{t}', (titles[id] || {}).title || '')))) return;
  try { await api('/api/chat/' + encodeURIComponent(id) + '/' + what, what === 'pin' ? { pinned: !box.dataset.pinned } : {}); } catch (err) { alert(err.message); }
  lastList = ''; loadList();
}
function startRename(box) {
  const id = box.dataset.chat, row = box.querySelector('.row'), old = (titles[id] || {}).title || '';
  if (!row || renaming) return;
  const edit = document.createElement('div');
  edit.className = 'row editing' + (row.classList.contains('child') ? ' child' : '');
  edit.innerHTML = '<span class="mark"></span><input type="text" enterkeyhint="done" autocomplete="off" maxlength="80" aria-label="' + esc(S.renameFull) + '">';
  const input = edit.querySelector('input');
  input.value = old;
  row.replaceWith(edit);
  renaming = id;
  input.focus(); input.setSelectionRange(0, input.value.length);
  let done = false;
  const finish = async save => {
    if (done) return;
    done = true;
    const name = input.value.trim();
    if (save && name && name !== old) { try { await api('/api/chat/' + encodeURIComponent(id) + '/rename', { title: name }); } catch (err) { alert(err.message); } }
    renaming = null; lastList = ''; loadList();
  };
  input.addEventListener('keydown', e => {
    if (e.isComposing) return;
    if (e.key === 'Enter') { e.preventDefault(); input.blur(); }
    else if (e.key === 'Escape') { e.preventDefault(); finish(false); }
  });
  input.addEventListener('blur', () => finish(true));
}
// Held (or right-clicked on a Mac): the same three in the sheet.
function chatMenu(box) {
  const id = box.dataset.chat;
  sheetItem = null; sheetMenu = { id, box };
  $('sheetBody').innerHTML = '<h3 class="mtitle">' + esc((titles[id] || {}).title || '') + '</h3><div class="sheetmenu">' +
    (box.querySelector('.ren') ? '<button type="button" data-menu="rename">' + esc(S.renameFull) + '</button>' : '') +
    '<button type="button" data-menu="pin">' + esc(box.dataset.pinned ? S.unpin : S.pin) + '</button>' +
    '<button type="button" data-menu="delete" class="danger"' + (box.dataset.working ? ' disabled' : '') + '>' + esc(S.delete) + '</button></div>' +
    '<div class="sheetmenu"><button type="button" data-menu="">' + esc(S.cancel) + '</button></div>';
  $('sheet').scrollTop = 0;
  sheetShow(true);
}
$('list').addEventListener('contextmenu', e => {
  const box = e.target.closest('.swipe.chat');
  if (!box || e.target.closest('input')) return;
  e.preventDefault();
  if (!sheetOpen) chatMenu(box);
});
$('compose').addEventListener('click', () => go('#new'));

// An AI's request in the inbox (a row with data-dismiss; approvals and TODO items have none) leaves it with a swipe to the
// left, as in Mail: past a short way the button stays out (tap it), past 60% of the row or with a flick the request goes at
// once (POST /api/inbox/<room>/dismiss: the Mac panel's ✓; the answer stays in the chat). Undo is in the toast for a few
// seconds. Swipes to the right do nothing here (they are Back in a chat); in Safari not from the edges, Safari's own swipes.
// A chat row swipes the same way to its three buttons, but a long swipe only opens them (Delete asks first), and a
// row held still for half a second opens its menu in the sheet.
const SW_BUTTON = 88, SW_CHAT = 74;
let sw = null, swOpen = null, swAt = 0, toastRoom = null, toastTimer = null, hold = null;
function swBusy() { return !!swOpen || !!(sw && sw.on); }
function swWidth(box) { return box.dataset.chat ? SW_CHAT * box.querySelectorAll('.actbtn').length : SW_BUTTON; }
function swSet(box, x, animate) {
  const row = box.querySelector('.row'), buttons = box.querySelectorAll('.actbtn'), w = Math.max(swWidth(box), -x) / buttons.length;
  row.style.transition = animate ? '' : 'none';
  row.style.transform = x ? 'translateX(' + x + 'px)' : '';
  buttons.forEach(b => { b.style.width = w + 'px'; });
  if (x) box.classList.add('moving'); else setTimeout(() => { if (!row.style.transform) box.classList.remove('moving'); }, 260);
}
function swClose() { if (swOpen) { swSet(swOpen, 0, true); swOpen = null; } }
function holdStop() { if (hold) { clearTimeout(hold.timer); hold = null; } }
$('list').addEventListener('touchstart', e => {
  sw = null; holdStop();
  const box = e.target.closest('.swipe');
  if (swOpen && box !== swOpen) { swClose(); swAt = Date.now(); return; }   // a touch elsewhere puts the open one back
  if (!box || e.touches.length !== 1 || e.target.closest('.actbtn, input')) return;
  const t = e.touches[0];
  if (box.dataset.chat && box !== swOpen) {
    hold = { x: t.clientX, y: t.clientY, timer: setTimeout(() => { hold = null; sw = null; swAt = Date.now() + 600; chatMenu(box); }, 500) };
  }
  if (!standalone && (t.clientX < 24 || t.clientX > innerWidth - 24)) return;
  sw = { box, x: t.clientX, y: t.clientY, on: false, dx: 0, base: box === swOpen ? -swWidth(box) : 0, lastX: t.clientX, lastT: e.timeStamp, v: 0 };
}, { passive: true });
$('list').addEventListener('touchmove', e => {
  if (hold && Math.hypot(e.touches[0].clientX - hold.x, e.touches[0].clientY - hold.y) > 10) holdStop();
  if (!sw) return;
  const t = e.touches[0], dx = t.clientX - sw.x, dy = t.clientY - sw.y;
  if (!sw.on) {
    if (Math.abs(dx) < 10 && Math.abs(dy) < 10) return;
    if (Math.abs(dx) > Math.abs(dy) * 1.4 && (dx < 0 || sw.base)) sw.on = true; else { sw = null; return; }
  }
  e.preventDefault();
  sw.v = (t.clientX - sw.lastX) / Math.max(1, e.timeStamp - sw.lastT); sw.lastX = t.clientX; sw.lastT = e.timeStamp;
  let x = Math.min(0, sw.base + dx);
  const full = swWidth(sw.box);
  if (sw.box.dataset.chat && x < -full) x = -full + (x + full) * 0.3;   // past its buttons the row follows less
  sw.dx = x;
  swSet(sw.box, sw.dx, false);
}, { passive: false });
function swEnd() {
  holdStop();
  const d = sw; sw = null;
  if (!d || !d.on) return;
  swAt = Date.now();
  const full = swWidth(d.box);
  if (!d.box.dataset.chat && (-d.dx > d.box.offsetWidth * 0.6 || (d.v < -0.9 && -d.dx > full))) { dismissRow(d.box); return; }
  if (-d.dx > Math.min(full, SW_BUTTON) * 0.6 && d.v < 0.45) { swSet(d.box, -full, true); swOpen = d.box; }
  else { swSet(d.box, 0, true); if (swOpen === d.box) swOpen = null; }
}
$('list').addEventListener('touchend', swEnd, { passive: true });
$('list').addEventListener('touchcancel', swEnd, { passive: true });
async function dismissRow(box) {
  if (!box || box.classList.contains('gone')) return;
  const room = box.dataset.dismiss;
  if (swOpen === box) swOpen = null;
  swSet(box, -box.offsetWidth, true);
  box.style.height = box.offsetHeight + 'px';
  requestAnimationFrame(() => { box.classList.add('gone'); box.style.height = '0px'; });
  try { await api('/api/inbox/' + encodeURIComponent(room) + '/dismiss', {}); toastShow(room); } catch (err) { alert(err.message); }
  lastList = ''; loadList();
}
function toastShow(room) {
  toastRoom = room; $('toast').classList.remove('gone');
  clearTimeout(toastTimer); toastTimer = setTimeout(toastHide, 6000);
}
function toastHide() { clearTimeout(toastTimer); toastRoom = null; $('toast').classList.add('gone'); }
$('toastUndo').addEventListener('click', async () => {
  const room = toastRoom; toastHide();
  if (!room) return;
  try { await api('/api/inbox/' + encodeURIComponent(room) + '/restore', {}); } catch (err) { alert(err.message); }
  lastList = ''; loadList();
});
const usagePanel = $('usagePanel'), usageRefresh = $('usageRefresh'), usageStatus = $('usageStatus');
let usageTimer = null, usagePending = false, usageSnapshot = null, usageBurst = null;

function usageReadingTimes(data) {
  // The footer shows the oldest reading, which can stay the same when one account is still cached.
  return stable(data.groups.map(group => group.accounts.map(account => account.checkedAt)));
}

function usageRefill(resetsAt, now) {
  if (resetsAt === null) return S.usageUnused;
  if (resetsAt <= now) return S.usageRefilled;
  const minutes = Math.floor((resetsAt - now) / 60000);
  let time;
  if (minutes < 60) {
    time = S.usageMinutes.replace('{n}', Math.max(minutes, 1));
  } else if (minutes < 1440) {
    time = S.usageHours.replace('{n}', Math.floor(minutes / 60));
    if (minutes % 60) time += ' ' + S.usageMinutes.replace('{n}', minutes % 60);
  } else {
    time = S.usageDays.replace('{n}', Math.floor(minutes / 1440));
    const hours = Math.floor((minutes % 1440) / 60);
    if (hours) time += ' ' + S.usageHours.replace('{n}', hours);
  }
  return S.usageRefills.replace('{time}', time);
}

// The menu bar's short time to refill: "2h 36m", "2d 19h".
function usageShort(resetsAt, now) {
  if (resetsAt === null) return '—';
  const minutes = Math.max(0, Math.ceil((resetsAt - now) / 60000));
  if (minutes === 0) return S.usageSoon;
  if (minutes < 60) return S.usageMinutes.replace('{n}', minutes);
  const [big, small, size, rest] = minutes < 1440
    ? [S.usageHours, S.usageMinutes, 60, minutes % 60]
    : [S.usageDays, S.usageHours, 1440, Math.floor((minutes % 1440) / 60)];
  const head = big.replace('{n}', Math.floor(minutes / size));
  return rest ? head + ' ' + small.replace('{n}', rest) : head;
}

function usageRemaining(limit, now) { return limit.resetsAt !== null && limit.resetsAt <= now ? 100 : limit.left; }
function usageLevel(remaining) { return remaining < 10 ? ' usageCritical' : remaining < 30 ? ' usageLow' : ''; }

function usageCell(limit, now) {
  if (!limit) return '<span class="usageCell usageSmall">—</span>';
  const remaining = usageRemaining(limit, now);
  return '<span class="usageCell' + usageLevel(remaining) + '">' +
    '<span class="usageBar" aria-hidden="true"><i style="width:' + remaining + '%"></i></span>' +
    '<span class="usageLeft">' + Math.round(remaining) + '%</span>' +
    '<span class="usageTime">' + esc(usageShort(limit.resetsAt, now)) + '</span></span>';
}

// "Claude (개인)" under the Claude title reads "개인", as in the menu bar.
function usageShortName(name, group) {
  if (!name.startsWith(group)) return name;
  const rest = name.slice(group.length).trim();
  return /^\(.*\)$/.test(rest) ? rest.slice(1, -1) : rest || name;
}

const usageOpen = new Set();   // rows the user opened stay open across the 45-second refreshes

function usageRow(g, a, now) {
  const key = g.provider + '\n' + a.name;
  const login = a.needsLogin && g.provider !== 'ollama';
  const more = Boolean(a.note || a.extras.length || login);
  const mark = login ? '<span class="usageMark usageWarn" aria-hidden="true">!</span>'
    : more ? '<span class="usageMark" aria-hidden="true">ⓘ</span>' : '';
  let cells;
  if (a.checkedAt === null && !a.fiveHour && !a.weekly && !a.note && !a.extras.length) {
    cells = '<span class="usageSpan usageSmall">' + esc(S.usageChecking) + '</span>';
  } else if (!a.fiveHour && !a.weekly && (login || a.extras.length)) {
    cells = login ? '<span class="usageSpan usageSmall usageLogin">' + esc(S.usageLogin) + '</span>'
      : '<span class="usageSpan usageSmall">' + esc(a.extras[0]) + '</span>';
  } else {
    cells = usageCell(a.fiveHour, now) + usageCell(a.weekly, now);
  }
  const open = usageOpen.has(key);
  const line = (label, limit) => limit ? '<p>' + esc(S.usageDetailLine.replace('{label}', label)
    .replace('{n}', Math.round(usageRemaining(limit, now))).replace('{time}', () => usageRefill(limit.resetsAt, now))) + '</p>' : '';
  const detail = !open ? '' : '<div class="usageDetail usageSmall">' +
    (a.plan ? '<p>' + esc(a.plan) + '</p>' : '') + line(S.usageFive, a.fiveHour) + line(S.usageWeek, a.weekly) +
    a.extras.map(extra => '<p>' + esc(extra) + '</p>').join('') +
    (a.note ? '<p>' + esc(a.note) + '</p>' : '') +
    (login ? '<p class="usageLogin">' + esc(S.usageLogin) + '</p>' : '') + '</div>';
  return '<button class="usageRow" type="button" aria-expanded="' + open + '" data-key="' + esc(key) + '">' +
    '<span class="usageName"><span>' + esc(usageShortName(a.name, g.name)) + '</span>' +
    (a.plan ? '<span class="usageSmall usagePlan">' + esc(a.plan) + '</span>' : '') + mark + '</span>' +
    cells + '</button>' + detail;
}

function renderUsage(data) {
  const now = Date.now();
  const minutes = Math.max(0, Math.floor((now - data.checkedAt) / 60000));
  const age = data.checkedAt === null ? S.usageNoReading : minutes > 0 ? S.usageAge : S.usageRecent;
  $('usageAge').textContent = age.replace('{n}', minutes).replace('{device}', () => data.device);
  const groups = data.groups.filter(g => g.accounts.length);
  $('usageAccounts').innerHTML = !groups.length ? '<p class="note">' + esc(S.usageEmpty) + '</p>' :
    '<div class="usageCols" aria-hidden="true"><span>' + esc(S.usageAccountCol) + '</span><span>' + esc(S.usageFive) +
    '</span><span>' + esc(S.usageWeek) + '</span></div>' +
    groups.map(g => '<section class="usageGroup"' + colorStyle(g.color) + '><h3>' + esc(g.name) + '</h3>' +
      g.accounts.map(a => usageRow(g, a, now)).join('') + '</section>').join('');
}

$('usageAccounts').addEventListener('click', e => {
  const row = e.target.closest('.usageRow');
  if (!row || !usageSnapshot) return;
  const key = row.dataset.key;
  usageOpen.has(key) ? usageOpen.delete(key) : usageOpen.add(key);
  renderUsage(usageSnapshot);
});

async function loadUsage(refresh = false) {
  clearTimeout(usageTimer);
  if (!usagePanel.open || document.hidden || usagePending) return;
  if (!KEY) { usageStatus.textContent = S.noKey; return; }
  usagePending = true;
  usageRefresh.disabled = true;
  if (!usageSnapshot) usageStatus.textContent = S.usageLoading;
  try {
    usageSnapshot = await api(refresh ? '/api/usage/refresh' : '/api/usage', refresh ? {} : undefined, 8000);
    if (!usagePanel.open) return;
    renderUsage(usageSnapshot);
    if (refresh && usageSnapshot.refreshStarted) {
      usageBurst = { times: usageReadingTimes(usageSnapshot), deadline: performance.now() + 20000 };
      usageStatus.textContent = S.usageRefreshing;
    } else if (refresh) {
      usageStatus.textContent = S.usageThrottled;
    } else if (!usageBurst || usageReadingTimes(usageSnapshot) !== usageBurst.times) {
      usageBurst = null;
      usageStatus.textContent = '';
    } else if (performance.now() >= usageBurst.deadline) {
      usageBurst = null;
      usageStatus.textContent = S.usageWaiting;
    } else {
      usageStatus.textContent = S.usageRefreshing;
    }
  } catch {
    if (usageBurst && performance.now() >= usageBurst.deadline) usageBurst = null;
    if (usagePanel.open) usageStatus.textContent = S.offline;
  } finally {
    usagePending = false;
    usageRefresh.disabled = Boolean(usageBurst);
    if (usagePanel.open && !document.hidden) {
      const delay = usageBurst ? Math.min(3000, Math.max(0, usageBurst.deadline - performance.now())) : 45000;
      usageTimer = setTimeout(loadUsage, delay);
    }
  }
}

$('usageTool').setAttribute('aria-label', S.usage);
$('usageTitle').textContent = S.usage;
$('usageClose').textContent = S.usageClose;
usageRefresh.textContent = S.usageRefresh;
$('usageTool').addEventListener('click', () => {
  usagePanel.showModal();
  if (usageSnapshot) renderUsage(usageSnapshot);
  loadUsage();
});
$('usageClose').addEventListener('click', () => usagePanel.close());
usagePanel.addEventListener('close', () => {
  if (usagePanel.open) return;
  clearTimeout(usageTimer);
  usageBurst = null;
  usageRefresh.disabled = usagePending;
  usageStatus.textContent = '';
});
usageRefresh.addEventListener('click', () => loadUsage(true));
document.addEventListener('visibilitychange', () => loadUsage());
// Permissions. A read begun before a write (or before leaving this screen) cannot replace its answer.
let perm = null, permRequest = 0, permBusy = false, permOffline = '', permNotice = '', permPair = null;
let permAI = null, permScroll = 0, permRecent = false;
$('listTitle').addEventListener('click', () => go('#perm'));
// RemotePush forwards notification hashes. A second notification while already here has no hashchange.
if ('serviceWorker' in navigator) navigator.serviceWorker.addEventListener('message', e => {
  if (!e.data || e.data.open !== '#perm') return;
  if (current === 'perm') {
    if (sheetOpen) sheetShow(false);
    permDetail(null); $('chatScroll').scrollTop = 0; poll();
  } else {
    if (current) pushed = false;
    if (location.hash !== '#perm') location.hash = '#perm';
  }
});
function permDetail(id) {
  if (id !== null) permScroll = $('chatScroll').scrollTop;
  permAI = id; renderPerm();
  $('chatScroll').scrollTop = id === null ? permScroll : 0;
}
function permWritable() { return perm && perm.canChange && !permOffline && !permBusy; }
function permAccept(data) {
  if (!data.version || !data.auto) throw new Error();
  if (sheetOpen && (!data.canChange || perm && perm.version !== data.version)) {
    sheetShow(false); permNotice = S.permStale;
  }
  perm = data; permOffline = '';
  if (perm.canChange) permPair = null;
  showMac(data.device);
}
function permError(e) {
  if (e.status === 403 && e.data.pair && perm) {
    perm.canChange = false; permOffline = ''; permAI = null; $('chatScroll').scrollTop = 0;
  } else if (!e.status || e.status === 401 || e.status >= 500) {
    permOffline = e.status === 401 ? S.noKey : S.offline;
  } else permNotice = e.data.error || S.permFailed;
  if (sheetOpen) sheetShow(false);
}
window.addEventListener('offline', () => {
  if (current === 'perm') { permError({}); renderPerm(); }
});
window.addEventListener('online', () => { if (current === 'perm') poll(); });
async function loadPerm() {
  if (permBusy) return;
  if (!KEY) { permOffline = S.noKey; renderPerm(); return; }
  const request = ++permRequest;
  try {
    const data = await api('/api/perm', undefined, 8000);
    if (request !== permRequest) return;
    permAccept(data);
  } catch (e) {
    if (request !== permRequest) return;
    permError(e);
  }
  renderPerm();
}
async function permPost(path, body) {
  if (current !== 'perm' || !perm || permBusy || permOffline || (!perm.canChange && path !== '/api/perm/pair')) return;
  const request = ++permRequest;
  permBusy = true; permNotice = ''; renderPerm();
  try {
    const data = await api(path, body, 10000);
    if (request !== permRequest) return;
    if (path === '/api/perm/pair') {
      if (!/^\d{6}$/.test(data.code)) throw new Error();
      localStorage.setItem('permKey', body.key);
      permPair = { code:data.code, minutes:data.minutes, until:Date.now() + data.minutes * 60000 };
    } else if (path === '/api/perm/unpair') {
      localStorage.removeItem('permKey'); perm.canChange = false; $('chatScroll').scrollTop = 0;
    } else permAccept(data);
  } catch (e) {
    if (request !== permRequest) return;
    if (e.status === 409 && e.data.stale) {
      permBusy = false; permNotice = S.permStale;
      await loadPerm(); return;
    }
    if (e.status === 409 && e.data.confirm && !body.confirm) {
      // Keep the exact version the Mac asked about, even if it changes while the sheet is up.
      permSheet(e.data.question, e.data.detail, [{title:S.permOn, danger:true}], () =>
        permPost('/api/perm', { ...body, confirm:true }));
    } else permError(e);
  } finally {
    if (request === permRequest) { permBusy = false; renderPerm(); }
  }
}
function permSheet(title, detail, items, choose) {
  const box = $('sheetBody');
  box.innerHTML = '<h3>' + esc(title) + '</h3>' + (detail ? '<div class="ssub permDetail">' + esc(detail) + '</div>' : '') +
    '<div class="sheetmenu">' + items.map(i => '<button' + (i.danger ? ' class="danger"' : '') + '>' +
      (i.checked ? '✓ ' : '') + esc(i.title) + '</button>').join('') + '</div>' +
    '<div class="sheetmenu"><button>' + esc(S.cancel) + '</button></div>';
  box.querySelectorAll('button').forEach((b, i) => b.onclick = () => {
    if (!sheetOpen || current !== 'perm') return;
    sheetShow(false);
    if (items[i] && permWritable()) choose(items[i]);
  });
  $('sheet').scrollTop = 0; sheetShow(true);
}
function permPickers() {
  const a = perm.auto;
  return {
    autoLength: { title:S.permLength, value:a.length, options:a.lengths },
    autoScope: { title:S.permScope, value:a.scope, options:a.scopes },
    autoWait: { title:S.permWait, value:a.wait, options:a.waits }
  };
}
function permChange(change, enabled = true) {
  return ' data-change="' + esc(JSON.stringify(change)) + '"' + (enabled && permWritable() ? '' : ' disabled');
}
function permSegments(title, options, value, change, enabled) {
  return '<div class="segments" role="group" aria-label="' + esc(title) + '">' +
    options.map(o => '<button aria-pressed="' + (o.value === value) + '"' + permChange({ ...change, value:o.value }, enabled) +
      '>' + esc(o.title) + '</button>').join('') + '</div>';
}
function permRows(ai) {
  return '<div class="group">' + ai.rows.map(r => {
    const change = { what:'ai', account:ai.id, capability:r.capability };
    const on = r.value === 'on', triple = r.choices.length === 3;
    let control;
    if (!r.applies || r.locked) control = '<span class="value">' + (r.applies ? esc(S.permLocked) : '—') + '</span>';
    else if (triple) control = permSegments(r.title, r.choices.map(value => ({ value, title:perm.choiceTitles[value] })), r.value, change, r.enabled);
    else control = '<button class="sw" role="switch" aria-label="' + esc(r.title) + '" aria-checked="' + on + '"' +
      permChange({ ...change, value:on ? 'off' : 'on' }, r.enabled) + '></button>';
    return '<div class="pr' + (triple ? ' choices' : '') + (r.enabled ? '' : ' dim') + '"><div class="label">' +
      esc(r.title) + (r.help ? '<small>' + esc(r.help) + '</small>' : '') + '</div>' + control + '</div>';
  }).join('') + '</div>' + ai.notes.map(n => '<div class="foot">' + esc(n) + '</div>').join('');
}
function permGroups() {
  const a = perm.auto;
  let h = '';
  if (perm.live.length) h += '<div class="group live"><h3>' + esc(S.permLive) + '</h3>' +
    perm.live.map(i => '<div class="pr"><span class="label">' + esc(i.text) + '</span><button' +
      permChange({ what:'autoOff' }) + '>' + esc(S.permOff) + '</button></div>').join('') +
    '</div>';
  h += '<h3>' + esc(S.permAuto) + '</h3><div class="group">';
  for (const [what, p] of Object.entries(permPickers())) {
    const selected = p.options.find(o => o.value === p.value);
    const value = what === 'autoLength' && !a.on ? S.permOff : selected ? selected.title : '—';
    h += '<button class="pr" data-pick="' + what + '"' + (permWritable() ? '' : ' disabled') + '><span class="label">' +
      esc(p.title) + '</span><span class="value">' + esc(value) + '</span>' + ICON_CHEV + '</button>';
  }
  h += '<button class="pr" id="permRecent" aria-expanded="' + permRecent + '"><span class="label">' + esc(S.permRecent) +
    '</span><span class="value">' + a.recent.length + '</span>' + ICON_CHEV + '</button>';
  if (permRecent) h += a.recent.map(i => '<div class="pr"><div class="label">' + esc(i.title) +
    '<small>' + esc(new Date(i.at).toLocaleString()) + '\n' + esc(i.detail) + '</small></div></div>').join('');
  h += '</div><h3>' + esc(S.permAI) + '</h3><div class="group">' + perm.ais.map(ai =>
    '<button class="pr" data-ai="' + esc(ai.id) + '"><span class="label">' + esc(ai.name) +
    '</span><span class="value">' + esc(ai.summary) + '</span>' + ICON_CHEV + '</button>').join('') + '</div>';
  h += '<h3>' + esc(S.permMac) + '</h3><div class="group">' + perm.mac.map(m =>
    '<div class="pr"><span class="label">' + esc(m.title) + '</span>' + (m.ok === null ? '<span class="value">—</span>' : '') +
    '<span class="status' + (m.ok === true ? ' ok' : '') + '" role="img" aria-label="' +
    esc(m.ok === null ? S.permUnknown : m.ok ? S.allow : S.deny) + '"></span></div>').join('') +
    '</div><div class="foot">' + esc(S.permMacNote) + '</div>';
  if (perm.canChange) h += '<button class="pr center unpair" id="permUnpair"' + (permWritable() ? '' : ' disabled') + '>' + esc(S.permUnpair) + '</button>';
  return h;
}
function renderPerm() {
  const box = $('perm');
  if (!box) return;
  const ai = perm && perm.ais.find(a => a.id === permAI);
  if (!ai) permAI = null;
  $('backText').textContent = ai ? S.perm : S.list;
  $('chatTitle').textContent = ai ? ai.name : [perm && perm.device || macName, S.perm].filter(Boolean).join(' · ');
  $('chatSub').textContent = '';
  if (permPair && Date.now() >= permPair.until) { permPair = null; permNotice = S.permExpired; }
  let h = permOffline || permNotice ? '<div class="foot warning" role="alert">' + esc(permOffline || permNotice) + '</div>' : '';
  if (!perm && !h) h = '<div class="note">' + esc(S.reloading) + '</div>';
  if (perm && !perm.canChange) {
    h += '<div class="group pair"><b>' + esc(S.permView) + '</b>' + (permPair ?
      '<div class="digits">' + esc(permPair.code) + '</div>' + esc(S.permCode) + '<small>' + esc(S.permExpires.replace('{n}', permPair.minutes)) + '</small>' :
      '<button id="permPair"' + (permBusy || permOffline ? ' disabled' : '') + '>' + esc(S.permPair) + '</button>') + '</div>';
  }
  if (perm) h += ai ? permRows(ai) : permGroups();
  if (box._html !== h) { box._html = h; box.innerHTML = h; }
}
$('turns').addEventListener('click', e => {
  const b = e.target.closest('#perm button');
  if (!b || b.disabled || current !== 'perm' || !perm || sheetOpen) return;
  if (b.id === 'permRecent') { permRecent = !permRecent; renderPerm(); return; }
  if (b.dataset.ai) { permDetail(b.dataset.ai); return; }
  if (b.id === 'permPair') {
    const key = Array.from(crypto.getRandomValues(new Uint8Array(32)), n => n.toString(16).padStart(2, '0')).join('');
    permPost('/api/perm/pair', { key }); return;
  }
  if (!permWritable()) return;
  if (b.id === 'permUnpair') {
    if (confirm(S.permUnpairAsk)) permPost('/api/perm/unpair', {});
    return;
  }
  const version = perm.version;
  const send = change => permPost('/api/perm', { version, change, confirm:false });
  if (b.dataset.change) send(JSON.parse(b.dataset.change));
  if (b.dataset.pick) {
    const what = b.dataset.pick, p = permPickers()[what];
    const options = p.options.map(o => ({ ...o, checked:o.value === p.value }));
    if (what === 'autoLength') options.unshift({ title:S.permOff });
    permSheet(p.title, '', options, o => send(o.value === undefined ? { what:'autoOff' } : { what, value:o.value }));
  }
});

$('updTool').addEventListener('click', () => go('#update'));
$('updRow').addEventListener('click', e => { e.preventDefault(); go('#update'); });

// Updating this Mac from the phone: Update Now restarts the app, so the page loses it for a while. `track` (kept on this
// phone) says which version it left from; a new version answering means done, the old one answering again after the
// break (or reporting a failure) means it failed or went back, and 5 minutes without an answer says it may have.
let upd = null, updNote = null, track = JSON.parse(localStorage.getItem('updTrack') || 'null');
const LOST_AFTER = 5 * 60 * 1000;
function short(r) { return String(r || '').slice(0, 7); }
function saveTrack() { track ? localStorage.setItem('updTrack', JSON.stringify(track)) : localStorage.removeItem('updTrack'); }
async function loadUpdate() {
  try {
    const s = await api('/api/update', undefined, 8000);
    upd = s;
    if (track) {
      // The new app answers before it has acknowledged; only the installer's "installed" for this version is final.
      if (s.current && s.current !== track.from) {
        track.lostAt = null;
        if (s.last && s.last.result === 'installed' && s.last.revision === s.current) { updNote = { ok: true, text: S.updDone.replace('{r}', short(s.current)) }; track = null; }
        else track.confirming = true;
      }
      else if (s.busy || s.waiting) track.lostAt = null;   // a short break while it was still testing or building
      else { updNote = { ok: false, text: track.lostAt ? S.updRolledBack : S.updFailed }; track = null; }
      saveTrack();
    }
  } catch (e) {
    if (String(e.message) === '401') upd = { error: S.noKey };
    else if (track) { if (!track.lostAt) { track.lostAt = Date.now(); saveTrack(); } }
    else upd = Object.assign({}, upd, { error: e.message || S.offline });
  }
  renderUpdate();
}
function renderUpdate() {
  const s = upd || {}, offline = track && track.lostAt, confirming = track && !offline && track.confirming && s.current !== track.from;
  const shown = s.available || s.busy || s.waiting || track;
  $('updRow').classList.toggle('hidden', !shown || !!s.error && !track);
  $('updRowText').textContent = offline ? S.updRestarting : confirming ? S.updConfirming : s.progress ? s.progress.summary
    : s.waiting ? S.updWaitWork.replace('{n}', s.work || 0) : s.available ? S.updAvailable.replace('{a}', short(s.current)).replace('{b}', short(s.available)) : '';
  if (current !== 'update') return;
  let h = '<div class="upd">';
  if (s.error && !track) h += '<div class="fail">' + esc(s.error) + '</div>';
  if (s.current !== undefined) h += '<div class="kv"><span>' + esc(S.updCurrent) + '</span><b>' + esc(short(s.current) || '?') + '</b></div>' +
    '<div class="kv"><span>' + esc(S.update) + '</span><span>' + esc(s.channelLabel || '') + '</span></div>';
  if (offline) {
    const lost = Date.now() - track.lostAt > LOST_AFTER;
    h += '<div class="state">' + (lost ? '' : '<span class="spin"></span>') + '<div' + (lost ? ' class="fail"' : '') + '>' + esc(lost ? S.updLost : S.updRestarting) + '</div></div>';
  } else if (confirming) {
    h += '<div class="state"><span class="spin"></span><div>' + esc(S.updConfirming) + '</div></div>';
  } else if (s.progress) {
    h += '<div class="state">' + (s.progress.failed ? '' : '<span class="spin"></span>') + '<div>' + esc(s.progress.summary) +
      (s.progress.line ? '<div class="small">' + esc(s.progress.line) + '</div>' : '') + '</div></div>';
  } else if (s.text) h += '<div class="state"><div>' + esc(s.text) + '</div></div>';
  if (s.waiting) h += '<div class="small">' + esc(S.updWaitWork.replace('{n}', s.work || 0)) + '</div>';
  if (updNote) h += '<div class="' + (updNote.ok ? 'ok' : 'fail') + '">' + esc(updNote.text) + '</div>';
  const free = s.current !== undefined && !s.busy && !s.waiting && !track;
  if (s.available && free) h += '<div class="avail">' + esc(S.updAvailable.replace('{a}', short(s.current)).replace('{b}', short(s.available))) + '</div>';
  if (s.current !== undefined) h += '<div class="buttons"><button class="deny" data-upd="check"' + (free ? '' : ' disabled') + '>' + esc(S.updCheck) + '</button>' +
    (s.available ? '<button class="allow" data-upd="install"' + (free ? '' : ' disabled') + '>' + esc(S.updInstall) + '</button>' : '') + '</div>';
  if (s.last) {
    const at = s.last.at ? new Date(s.last.at) : null;
    h += '<div class="last"><div><b>' + esc(S.updLast) + '</b> · ' + esc(S['res-' + s.last.result] || s.last.result) + (s.last.remote ? ' · ' + esc(S.updRemote) : '') +
      (s.last.revision ? ' · ' + esc(short(s.last.revision)) : '') + (at && !isNaN(at) ? ' · ' + esc(at.toLocaleString()) : '') + '</div>' +
      (s.last.detail ? '<div class="small">' + esc(s.last.detail) + '</div>' : '') + (s.last.log ? '<div class="small">' + esc(s.last.log) + '</div>' : '') + '</div>';
  }
  h += '</div>';
  if ($('turns')._upd !== h) { $('turns')._upd = h; $('turns').innerHTML = h; }
}
$('turns').addEventListener('click', async e => {
  const b = e.target.closest('button[data-upd]'); if (!b || current !== 'update') return;
  const install = b.dataset.upd === 'install';
  if (install && !confirm(S.updConfirm.replace('{n}', (upd && upd.work) || 0))) return;
  b.disabled = true;
  updNote = null;
  try {
    const s = await api('/api/update/' + b.dataset.upd, {});
    upd = s;
    if (install) { track = { from: s.current, to: s.available || '', at: Date.now() }; saveTrack(); }
  } catch (err) { alert(err.message); }
  renderUpdate();
});

// Search like the Mac sidebar: titles, messages and answers; a result opens its chat at the turn it was found in.
function highlight(text, words) {
  const html = esc(text); if (!words) return html;
  const w = esc(words).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  return html.replace(new RegExp(w, 'gi'), x => '<mark>' + x + '</mark>');
}
async function runSearch() {
  const q = $('q').value.trim();
  if (!q) return;
  try {
    const data = await api('/api/search?q=' + encodeURIComponent(q));
    if (!searching || $('q').value.trim() !== q) return;
    $('list').innerHTML = '<div class="section">' + esc(S.results) + '</div>' + (data.results.length ? data.results.map(r => {
      titles[r.id] = titles[r.id] || { title: r.title, detail: '' };
      return '<a class="row result" href="#c=' + encodeURIComponent(r.id) + '" data-id="' + esc(r.id) + '"' + (r.turn ? ' data-turn="' + esc(r.turn) + '"' : '') +
        ' data-words="' + esc(r.words || '') + '"><span class="name"><div>' + highlight(r.title, r.words) + '</div>' +
        (r.snippet ? '<div class="snippet">' + highlight(r.snippet, r.words) + '</div>' : '') + '<div class="sub">' + esc(r.date || '') + '</div></span></a>';
    }).join('') : '<div class="note">' + esc(S.noResults) + '</div>');
  } catch (e) { $('list').innerHTML = '<div class="note">' + esc(e.message || S.offline) + '</div>'; }
}
function endSearch() {
  $('q').value = ''; $('q').blur(); searching = false; lastList = '';
  $('qClear').classList.add('hidden'); $('qCancel').classList.add('hidden'); poll();
}
$('q').addEventListener('focus', () => $('qCancel').classList.remove('hidden'));
$('q').addEventListener('input', () => {
  const q = $('q').value.trim();
  $('qClear').classList.toggle('hidden', !$('q').value);
  clearTimeout(searchTimer);
  if (!q) { if (searching) { searching = false; lastList = ''; poll(); } return; }
  searching = true; searchTimer = setTimeout(runSearch, 250);
});
$('q').addEventListener('keydown', e => { if (e.key === 'Enter') { clearTimeout(searchTimer); runSearch(); $('q').blur(); } });
$('q').addEventListener('blur', () => { if (!$('q').value) $('qCancel').classList.add('hidden'); });
$('qClear').addEventListener('click', e => { e.preventDefault(); $('q').value = ''; $('q').dispatchEvent(new Event('input')); $('q').focus(); });
$('qCancel').addEventListener('click', endSearch);

// Only the summary is drawn in the chat. Keep the original rows for the sheet, including pictures and copy actions.
let opinion = null;
function opinionButton(a, stance) {
  return '<span class="aidot"' + colorStyle(a.color) + '></span><span>' + esc(a.name) + '</span>' +
    (stance ? '<span class="stance">' + esc(stance) + '</span>' : '');
}
function renderOpinion(t) {
  const d = t.digest;
  const el = renderTurn({ ...t, ...d, digest:null, name:d.name + ' · ' + S.opinionSummary });
  el._answers = t.chips ? t.chips.map(c => ({
    ...(t.answers[c.answer] || { text:S.opinionMissing }), name:c.name, color:c.color, failed:c.failed
  })) : t.answers;
  const chips = document.createElement('div');
  chips.className = 'opinions';
  chips.innerHTML = el._answers.map((a, i) => {
    const failed = a.failed ?? (a.error != null);
    const stance = failed ? S.opinionFailed : Object.prototype.hasOwnProperty.call(d.stances, a.name) ? d.stances[a.name] : '';
    return '<button type="button" class="opinionChip" data-answer="' + i + '" aria-haspopup="dialog">' + opinionButton(a, stance) + '</button>';
  }).join('');
  chips.onclick = e => {
    const b = e.target.closest('[data-answer]');
    if (b) showOpinion(el, +b.dataset.answer);
  };
  el.append(chips);
  return el;
}
function showOpinion(el, index, refresh = false) {
  const answers = el._answers, a = answers[index], q = el.previousElementSibling;
  if (!a) { sheetShow(false); return; }
  const top = refresh ? $('sheet').scrollTop : 0;
  opinion = { el, index };
  sheetItem = null; sheetMenu = null;
  const body = $('sheetBody');
  body.innerHTML = '<div class="opinionHead"><div class="opinionBar"><div class="opinionTabs">' +
    answers.map((answer, i) => '<button type="button" data-answer-tab="' + i + '" aria-pressed="' + (i === index) + '">' +
      opinionButton(answer) + '</button>').join('') +
    '</div><button type="button" class="opinionClose">' + esc(S.opinionClose) + '</button></div>' +
    (q && q.dataset.key === el.dataset.key.replace(/\.digest$/, '.q') && q._text ? '<div class="opinionQuestion">' + esc(q._text) + '</div>' : '') + '</div>';
  body.querySelector('.opinionClose').onclick = () => sheetShow(false);
  const tabs = body.querySelector('.opinionTabs');
  tabs.onclick = e => {
    const b = e.target.closest('[data-answer-tab]');
    if (b) showOpinion(el, +b.dataset.answerTab);
  };
  // A failed reply stores the same message in text and error. Show it once.
  const reply = renderTurn({ ...a, day:null, text:a.error === a.text ? '' : a.text });
  reply.addEventListener('click', turnClick);
  body.append(reply);
  sheetShow(true);
  $('sheet').scrollTop = top;
  const active = tabs.children[index];
  tabs.scrollLeft = active.offsetLeft - tabs.offsetLeft - (tabs.clientWidth - active.offsetWidth) / 2;
  if (!refresh) active.focus({ preventScroll:true });
}

// The chat: each message is drawn once and redrawn only when it changes (answers being written, a new status),
// so pictures do not reload and the page does not flicker while an answer comes in.
const replyDrafts = new Map();
let returnPoint = null, replyGesture = null, replyTimer = null;
function quoteHTML(lines) {
  if (!lines || !lines.length) return '';
  const line = q => '<button type="button" class="quoteLine" ' + (q.target ? 'data-jump-reply="' + esc(q.target) + '"' : 'disabled') +
    '>↩ <b>' + esc(q.title) + '</b><span>' + esc(q.text) + '</span>' + (q.target ? '⌃' : '') + '</button>';
  return line(lines[0]) + (lines.length === 1 ? '' : '<details class="extraQuotes"><summary class="replyMore">' +
    esc(S.replyMore.replace('{n}', lines.length - 1)) + '</summary>' + lines.slice(1).map(line).join('') + '</details>');
}
function replyButton(answer) {
  return answer ? '<button type="button" class="replyStart">↩ ' + esc(S.reply) + '</button>' : '';
}
function replyPayload(ref) {
  return ref ? {key:ref.key, version:ref.version, selection:ref.selection} : undefined;
}
function drawReplyBar() {
  const bar = $('replyBar'), ref = replyDrafts.get(current);
  bar.innerHTML = ref ? barHTML(ref, ref.key) : '';
}
function barHTML(ref, key) {
  return '<div class="replyBar"><button type="button" data-jump-reply="' + esc(key) + '"><b>↩ ' +
    esc(S.replyTo.replace('{name}', ref.name)) + '</b><span>' + esc(ref.selection || ref.preview) +
    '</span></button><button type="button" class="replyCancel" aria-label="' + esc(S.replyCancel) + '">×</button></div>';
}
function chooseAnswer(el, selection) {
  if (!el || !el.isConnected || !el._answer || !chatId) return;
  if (selection && Array.from(selection).length > 800) { alert(S.replyLimit); return; }
  const ref = {...el._answer, selection};
  if (el.closest('.rsheet')) { roomReply(ref); return; }
  if (opinion) sheetShow(false);
  replyDrafts.set(current, ref); drawReplyBar(); $('text').focus();
}
function flashReply(el) {
  if (!el) return;
  el.scrollIntoView({block:'center'});
  el.classList.remove('replyFlash'); void el.offsetWidth; el.classList.add('replyFlash');
}
function clearReturn() {
  returnPoint = null;
  const b = $('replyReturn'); if (b) b.remove();
}
function visitReply(key, source) {
  const list = [...$('turns').children];
  let dest = list.find(e => e.dataset.key === key || e._answer?.key === key);
  if (!dest) {
    const parent = list.find(e => e._answers?.some(a => a.answer?.key === key));
    if (!parent) return;
    showOpinion(parent, parent._answers.findIndex(a => a.answer?.key === key));
    dest = $('sheetBody').querySelector('.turn');
  }
  if (!dest) return;
  clearReturn();
  const scroll = $('chatScroll'), origin = source.closest('.turn');
  returnPoint = {top:scroll.scrollTop, key:origin?.dataset.key, offset:origin?.getBoundingClientRect().top};
  const b = document.createElement('button');
  b.id = 'replyReturn'; b.className = 'replyReturn'; b.textContent = S.replyBack;
  b.onclick = () => {
    const point = returnPoint; clearReturn();
    if (opinion) sheetShow(false);
    const old = [...$('turns').children].find(e => e.dataset.key === point.key);
    if (old && point.key) scroll.scrollTop += old.getBoundingClientRect().top - point.offset;
    else { scroll.scrollTop = point.top; $('text').focus(); }
  };
  $('footer').prepend(b); flashReply(dest);
}
document.addEventListener('click', e => {
  const el = e.target.closest('.turn,.rpost'), room = e.target.closest('.rsheet');
  if (e.target.closest('.replyStart')) chooseAnswer(el);
  if (e.target.closest('.replyPart')) chooseAnswer(el, e.target.closest('.replyPart')._selection);
  if (e.target.closest('.replyCancel')) {
    if (room) roomReply(null);
    else { replyDrafts.delete(current); drawReplyBar(); }
  }
  const jump = e.target.closest('[data-jump-reply]');
  if (jump) {
    if (room) visitPost(jump.dataset.jumpReply);
    else visitReply(jump.dataset.jumpReply, jump);
  }
});
document.addEventListener('selectionchange', () => {
  const sel = getSelection(), old = document.querySelector('.replyPart');
  const md = sel?.anchorNode?.parentElement?.closest('.md'), el = md?.closest('.turn,.rpost');
  if (!sel || sel.isCollapsed || !el?._answer || !md.contains(sel.focusNode) || !sel.toString().trim()) {
    if (old) setTimeout(() => { if (getSelection()?.isCollapsed) old.remove(); }, 300);
    return;
  }
  if (old) old.remove();
  const b = document.createElement('button'); b.className = 'replyPart'; b.textContent = S.replyPart;
  b._selection = sel.toString().trim(); b.onmousedown = e => e.preventDefault();
  el.querySelector('.replyStart')?.after(b);
});
function clearGesture() {
  clearTimeout(replyTimer);
  if (replyGesture) {
    replyGesture.el.style.transform = ''; replyGesture.el.classList.remove('replyDrag');
  }
  replyGesture = null;
}
function replyMenu(el) {
  clearGesture(); drag = null;
  const menu = document.createElement('div'); menu.className = 'replyMenu';
  menu.innerHTML = '<button>' + esc(S.reply) + '</button><button>' + esc(S.copy) + '</button>';
  menu.children[0].onclick = () => chooseAnswer(el);
  menu.children[1].onclick = () => copyText(el._text, menu.children[1]);
  document.body.append(menu);
  setTimeout(() => document.addEventListener('click', () => menu.remove(), {once:true}), 300);
}
document.addEventListener('touchstart', e => {
  clearGesture();
  const el = e.target.closest('.turn,.rpost'), t = e.touches[0];
  if (e.touches.length !== 1 || !el?._answer || t.clientX < 32 || t.clientX > innerWidth - 24 ||
      e.target.closest('button,a,.code,.tablewrap,.pics,img,input,textarea,summary') || !getSelection().isCollapsed) return;
  replyGesture = {el,x:t.clientX,y:t.clientY,dx:0};
  if (e.target.closest('.who,.meta,.rphead')) replyTimer = setTimeout(() => replyMenu(el), 520);
}, {passive:true,capture:true});
document.addEventListener('touchmove', e => {
  const g = replyGesture; if (!g) return;
  const dx = e.touches[0].clientX - g.x, dy = e.touches[0].clientY - g.y;
  if (Math.abs(dx) < 10 && Math.abs(dy) < 10 && !g.on) return;
  clearTimeout(replyTimer);
  if (e.touches.length > 1 || !getSelection().isCollapsed || (!g.on && dx <= Math.abs(dy) * 1.4)) { clearGesture(); return; }
  drag = null; g.on = true; g.dx = Math.max(0, dx); e.preventDefault();
  g.el.style.transform = 'translateX(' + Math.min(74, g.dx) + 'px)'; g.el.classList.toggle('replyDrag', g.dx > 36);
}, {passive:false,capture:true});
document.addEventListener('touchend', () => {
  const g = replyGesture; clearGesture();
  if (g?.on && g.dx >= 58) chooseAnswer(g.el);
}, {passive:true,capture:true});
document.addEventListener('touchcancel', clearGesture, {passive:true,capture:true});

function renderTurn(t) {
  if (t.digest) return renderOpinion(t);
  const el = document.createElement('div');
  el.className = 'turn' + (t.mine ? ' mine' : '') + (t.mine && t.waiting ? ' queued' : '');
  el.dataset.key = t.key || '';
  el._text = t.text || ''; el._answer = t.answer;
  const pics = (t.images || []).map(u => '<img src="' + esc(picSrc(u)) + '" loading="lazy" alt="">').join('');
  const copy = '<button class="copy">' + ICON_COPY + '<span>' + esc(S.copy) + '</span></button>';
  let h = t.day ? '<div class="day">' + esc(t.day) + '</div>' : '';
  if (t.wake) {
    const line = '<span class="wakeLine">' + esc(t.wake) + '</span>';
    el.innerHTML = h + (t.details?.length > 1 ? '<details style="width:100%"><summary>' + line + '</summary>' + t.details.map(esc).join('<br>') + '</details>' : line);
    return el;
  }
  if (t.mine) {
    if (pics) h += '<div class="pics">' + pics + '</div>';
    h += quoteHTML(t.quotes);
    if (t.text) h += '<div class="bubble">' + esc(t.text).replace(/\n/g, '<br>') + '</div>';
    h += '<div class="meta">' + (t.waiting ? '<span>' + esc(S.queued) + '</span>' : '') + (t.time ? '<span>' + esc(t.time) + '</span>' : '') + (t.text ? copy : '') + '</div>';
  } else {
    h += '<div class="who"><span class="aidot"' + colorStyle(t.color) + '></span>' + esc(t.name || 'AI') + (t.model ? ' <span class="model">' + esc(t.model) + '</span>' : '') + '</div>' + quoteHTML(t.quotes) + stepsHtml(t);
    if (t.text) h += '<div class="md">' + markdown(t.text, t.places, !!t.waiting, t.made) + '</div>';
    if (pics) h += '<div class="pics">' + pics + '</div>' + (t.images || []).map(u => madeLine(t.made, u)).join('');
    if (t.status || (t.waiting && !t.text)) h += '<div class="status' + (t.approval ? ' warn' : '') + '"><span class="spin"></span><span>' + esc(t.status || S.working) +
      (t.since ? ' <span class="elapsed" data-since="' + t.since + '"></span>' : '') + '</span></div>';
    if (t.error) h += '<div class="error">' + esc(t.error) + '</div>';
    if ((t.text || t.answer) && !t.waiting) h += '<div class="meta">' + copy + (t.time ? '<span>' + esc(t.time) + '</span>' : '') + replyButton(t.answer) + '</div>';
  }
  el.innerHTML = h;
  return el;
}
function tick() {
  const now = Date.now() / 1000;
  document.querySelectorAll('.elapsed').forEach(e => {
    const m = Math.floor((now - +e.dataset.since) / 60);
    e.textContent = m < 1 ? S.justStarted : S.minutes.replace('{n}', m);
  });
}
setInterval(tick, 15000);
// Plan and step report stay above the scrolling transcript. Keep each item's fold across polls and visits.
const foldedPlans = new Set();
function planFrom(data) {
  const panel = $('plan'), step = data && data.step;
  $('chatBar').classList.toggle('step', !!step);
  $('backText').textContent = step ? data.parentTitle + ' · ' + step : S.list;
  $('stepStop').classList.add('hidden');
  const sig = data ? stable([data.id, data.plan, data.report]) : '';
  if (sig === panel._sig) return;
  panel._sig = sig;
  const items = data && data.plan || [];
  panel.classList.toggle('hidden', !items.length && !(data && data.report));
  panel.innerHTML = data && data.report ? '<div class="report"><b>' + esc(S.stepReport) + '</b> · ' + esc(data.report) + '</div>' :
    items.map(item => {
      const key = data.id + '/' + item.id, failed = item.steps.find(s => s.state === 'failed');
      const running = item.steps.filter(s => s.state === 'running').map(s => s.id);
      const warning = item.warning || (failed ? failed.id + ' ' + failed.label : '');
      const status = warning || (running.length ? running.join(', ') + ' ' + S.stepRunning : '');
      const summary = [item.id, item.done + '/' + item.total, status].filter(Boolean).join(' · ');
      return '<details data-plan="' + esc(key) + '"' + (foldedPlans.has(key) ? '' : ' open') + '><summary><span class="line' +
        (warning ? ' warning' : '') + '">' + esc(summary) + '</span></summary><span class="line goalLine">' + esc(item.goal) + '</span>' +
        '<progress value="' + item.done + '" max="' + Math.max(1, item.total) + '" aria-label="' + esc(item.id) + '"></progress>' +
        item.steps.map(s => {
          const line = stepDot(s) + '<span class="line">' + esc(s.id + ' ' + s.title) + '</span><small>' + esc(s.label) + '</small>';
          const cls = ' class="planStep ' + esc(s.state) + '"';
          return s.room ? '<a' + cls + ' href="#c=' + encodeURIComponent(s.room) + '">' + line + ' ›</a>' : '<div' + cls + '>' + line + '</div>';
        }).join('') + '</details>';
    }).join('');
}
$('plan').addEventListener('toggle', e => {
  const el = e.target;
  if (!el.dataset.plan) return;
  if (el.open) foldedPlans.delete(el.dataset.plan); else foldedPlans.add(el.dataset.plan);
  holdEnd();
}, true);
function switchChat(hash) {
  jump = null;
  history.replaceState(null, '', hash);
  route();
}
$('plan').addEventListener('click', e => {
  const a = e.target.closest('a.planStep');
  if (a) { e.preventDefault(); switchChat(a.hash); }
});
function renderChat(data, first) {
  const box = $('chatScroll'), atEnd = first || box.scrollHeight - box.scrollTop - box.clientHeight < 90, height = box.scrollHeight;
  showMac(data.device);
  setPicks(data);
  setConfig(data.config, data.working);
  notesFrom(data); ordersFrom(data); goalFrom(data); planFrom(data);
  $('chatTitle').textContent = data.title;
  $('chatSub').textContent = chatSub(data.project || '');
  if (data.readOnly) $('box').classList.add('hidden');
  else if ($('box').classList.contains('hidden')) showComposer();
  $('readOnly').classList.toggle('hidden', !data.readOnly || !!data.canStop);
  $('readOnly').textContent = data.step ? S.stepReadOnly : S.readOnly;
  $('hint').textContent = data.working ? (data.stopping ? S.stopping : S.answering) : '';
  setStop(data);
  const list = $('turns');
  if (!data.turns.length) { list.innerHTML = data.readOnly ? '' : '<div class="note">' + esc(S.askAnything) + '</div>'; }
  else {
    const old = new Map([...list.children].filter(e => e.dataset.key).map(e => [e.dataset.key, e]));
    [...list.children].forEach(e => { if (!e.dataset.key) e.remove(); });
    let prev = null;
    for (const t of data.turns) {
      const sig = stable(t);
      let el = old.get(t.key);
      if (!el || el._sig !== sig) { const fresh = renderTurn(t); fresh._sig = sig; if (el) { if (el.querySelector('.extraQuotes[open]') && fresh.querySelector('.extraQuotes')) fresh.querySelector('.extraQuotes').open = true; keepPictures(el, fresh); el.replaceWith(fresh); } el = fresh; }
      old.delete(t.key);
      const want = prev ? prev.nextSibling : list.firstChild;
      if (el !== want) list.insertBefore(el, want);
      prev = el;
    }
    old.forEach(e => e.remove());
  }
  if (opinion && !opinion.el.isConnected) {
    const el = [...list.children].find(e => e.dataset.key === opinion.el.dataset.key);
    if (el) showOpinion(el, opinion.index, true); else sheetShow(false);
  }
  const cards = stable(data.approvals);
  if ($('approvals')._sig !== cards) {
    $('approvals')._sig = cards;
    $('approvals').innerHTML = data.approvals.map(a => '<div class="approval"><b>' + esc((a.sub || '') + a.title) + '</b>' +
      approvalBody(a, 'data-id="' + esc(a.id) + '"', null) + '</div>').join('');
  }
  tick();
  if (jump && showFound()) return;
  // Only when the height changed: a redraw of the same height leaves the place alone.
  if (!returnPoint && atEnd && (first || box.scrollHeight !== height)) box.scrollTop = box.scrollHeight;
  bottomButton();
}
// A redrawn message takes over the old one's pictures, so they do not load again from zero height (and one still
// coming over a slow link, or waiting for its retry, keeps its progress); while any picture is still loading, the
// message keeps its old height (released when they are in, or after a few seconds).
function keepPictures(el, fresh) {
  const height = el.offsetHeight;   // before its pictures move over
  const old = new Map([...el.querySelectorAll('.pics img')].map(i => [picKey(i), i]));
  const waiting = [];
  fresh.querySelectorAll('.pics img').forEach(i => {
    const o = old.get(picKey(i));
    if (o) { old.delete(picKey(i)); i.replaceWith(o); if (!o.complete) waiting.push(o); } else waiting.push(i);
  });
  if (!waiting.length) return;
  fresh.style.minHeight = height + 'px';
  let left = waiting.length;
  const release = () => { fresh.style.minHeight = ''; holdEnd(); };
  waiting.forEach(i => { const done = () => { if (--left === 0) release(); }; i.addEventListener('load', done, { once: true }); i.addEventListener('error', done, { once: true }); });
  setTimeout(release, 4000);
}
// A search result's turn: scrolled into view with its words marked.
function showFound() {
  const el = [...$('turns').children].find(e => (e.dataset.key || '').startsWith(jump.turn));
  if (!el) return false;
  const words = jump.words; jump = null;
  if (words) {
    const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT), hits = [], low = words.toLowerCase();
    while (walker.nextNode()) if (walker.currentNode.nodeValue.toLowerCase().includes(low)) hits.push(walker.currentNode);
    for (const node of hits) {
      const span = document.createElement('span');
      span.innerHTML = highlight(node.nodeValue, words);
      node.replaceWith(span);
    }
  }
  el.classList.add('found');
  const box = $('chatScroll');
  box.scrollTop = el.offsetTop - 70;
  bottomButton();
  return true;
}
async function loadChat() {
  const id = chatId;
  const roomTask = roomOpen && roomOpen.chat === id ? loadOpenRoom(false) : null;
  try {
    const data = await api('/api/chat/' + encodeURIComponent(id) + (!opened ? '?open=1' : ''));
    if (id !== chatId) return;
    const first = !opened && !cache[id], same = cache[id] === data;   // the same object: a 304, nothing changed
    opened = true;
    cache[id] = data;
    if (same && lastChat) return;
    const text = stable(data);
    if (text === lastChat) return;
    lastChat = text;
    renderChat(data, first);
  } catch (e) { if (id === chatId && !cache[id]) $('chatTitle').textContent = e.message || S.offline; lastChat = ''; }
  finally { if (roomTask) await roomTask; }
}

// A project's info (GET /api/project?id=), only to read: nothing on it changes the project. It is read again every few
// seconds while open, like the Mac's tab, and redrawn only when something changed.
let infoId = null, lastInfo = '';
async function loadInfo() {
  const id = infoId, key = current;
  try {
    const data = await api('/api/project?id=' + encodeURIComponent(id));
    if (current !== key) return;
    const text = stable(data);
    if (text === lastInfo) return;
    lastInfo = text;
    renderInfo(data);
  } catch (e) { if (current === key && !lastInfo) $('turns').innerHTML = '<div class="note">' + esc(e.message || S.offline) + '</div>'; }
}
function infoSection(title, body, count) {
  return '<div class="isec"><h3>' + esc(title) + (count ? '<small>' + esc(count) + '</small>' : '') + '</h3>' + body + '</div>';
}
function infoRow(icon, name, path, extra, right, cls) {
  return '<div class="irow' + (cls ? ' ' + cls : '') + '"><span class="ic">' + icon + '</span><div class="im"><div>' + esc(name) + (extra || '') + '</div>' +
    (path ? '<div class="p">' + esc(path) + '</div>' : '') + '</div>' + (right ? '<span class="iright">' + right + '</span>' : '') + '</div>';
}
function renderInfo(d) {
  showMac(d.device);
  projects[d.id] = d.name;
  $('chatTitle').textContent = d.name; $('chatSub').textContent = chatSub(S.projectInfo);
  const hint = t => '<p class="ihint">' + esc(t) + '</p>';
  let h = '<div class="info"><div class="isum">' + esc(S.infoSummary.replace('{chats}', d.chats).replace('{todos}', (d.todos || []).length)) + '</div>';
  if (d.repository) {
    let body = d.kind === 'documents' ? hint(S.infoDocsHint) : '';
    for (const r of d.repository) {
      if (r.worktree) body += infoRow(ICON_FOLDER, r.path.split('/').pop(), r.path, '<span class="ibadge">' + esc(S.infoWorktree) + '</span>');
      if (r.remote) body += infoRow('🌐', r.remote, '', '', '');
    }
    if (body) h += infoSection(d.kind === 'documents' ? S.infoDocs : S.infoGit, body);
  }
  if (d.rules) {
    let body = hint(d.rules.length ? S.infoRulesHint : S.infoRulesNone);
    for (const r of d.rules) body += infoRow(ICON_DOC, r.name, r.path, r.note ? '<span class="ibadge">' + esc(r.note) + '</span>' : '');
    h += infoSection(S.infoRules, body);
  }
  const folders = d.folders || [];
  let fbody = hint(folders.some(f => f.kind === 'work') ? S.infoFoldersWork : S.infoFoldersHint);
  for (const f of folders) {
    const work = f.kind === 'work', off = f.kind === 'off';
    const extra = '<span class="ibadge">' + esc(f.badge) + '</span>' + (work ? '<span class="iwork">' + esc(S.infoWorkFolder) + '</span>' : '') +
      (f.exists ? '' : '<span class="imiss">' + esc(S.infoMissing) + '</span>');
    const right = esc(off ? S.infoOff : f.writable ? S.infoReadEdit : S.infoReadOnly);
    fbody += infoRow(work ? '★' : f.directory ? ICON_FOLDER : ICON_DOC, f.name, f.path, extra, right,
                     (work ? 'work' : '') + (off || !f.exists ? ' dim' : ''));
  }
  if (!folders.length) fbody += '<p class="ihint">' + esc(S.infoNone) + '</p>';
  h += infoSection(S.infoFolders, fbody);
  if ((d.links || []).length) h += infoSection(S.infoLinks, d.links.map(l => infoRow('🔗', l.title, l.url)).join(''));
  const kinds = { decision: S.memDecision, progress: S.memProgress, log: S.memLog };
  const memory = (d.memory || []).filter(k => k.total), used = memory.reduce((n, k) => n + k.total, 0);
  let mbody = hint(S.infoMemoryHint);
  for (const k of memory) {
    mbody += '<div class="irow"><div class="im"><div>' + esc(kinds[k.kind] || k.kind) + '</div></div><span class="iright">' + k.total + '</span></div>';
  }
  if (!used) mbody += '<p class="ihint">' + esc(S.memNone) + '</p>';
  h += infoSection(S.infoMemory, mbody, d.archived ? S.memArchived.replace('{n}', d.archived) : '');
  if ((d.chatOnly || []).length) {
    h += infoSection(S.infoChatOnly, hint(S.infoChatOnlyHint) + d.chatOnly.map(c =>
      infoRow(ICON_FOLDER, c.name, c.path, (c.chats ? '<span class="ibadge">' + esc(c.chats) + '</span>' : '') + (c.exists ? '' : '<span class="imiss">' + esc(S.infoMissing) + '</span>'), '', c.exists ? '' : 'dim')).join(''));
  }
  if (d.lock) {
    const line = d.lock.personal ? S.lockPersonal : S.lockEnterprise.split('{name}').join(d.lock.name);
    const left = d.lock.chatsLeft + d.lock.listsLeft > 0 ? '<p class="ihint" style="color:var(--warn)">' + esc(S.lockLeft.replace('{chats}', d.lock.chatsLeft).replace('{lists}', d.lock.listsLeft)) + '</p>' : '';
    h += infoSection(S.infoLock, '<p class="ihint">🔒 ' + esc(line) + '</p>' + left);
  }
  const todos = d.todos || [];
  let tbody = todos.length ? '' : '<p class="ihint">' + esc(S.todosNone) + '</p>', yours = todos.filter(t => t.yours).length;
  todos.forEach((t, i) => {
    if (i === 0 && yours) tbody += '<div class="ikind">' + esc(S.todosYours) + ' · ' + yours + '</div>';
    if (i === yours && yours) tbody += '<div class="ikind">' + esc(S.infoTodos) + ' · ' + (todos.length - yours) + '</div>';
    tbody += '<div class="irow itodo"><div class="im"><div>' + esc(t.title) + '</div></div><span class="iright st-' + esc(t.state) + '">' + esc(t.label) + '</span></div>';
  });
  h += infoSection(S.infoTodos, tbody, todos.length ? String(todos.length) : '');
  h += '<p class="ionly">' + esc(S.infoViewOnly) + '</p></div>';
  $('turns').innerHTML = h;
}

$('approvals').addEventListener('click', async e => {
  const b = e.target.closest('button[data-id]'); if (!b) return;
  b.closest('.approval').querySelectorAll('button').forEach(x => x.disabled = true);
  try { await api('/api/approval/' + encodeURIComponent(b.dataset.id), decision(b)); } catch (err) { alert(err.message); }
  lastChat = ''; poll();
});
function copyText(text, button) {
  const say = word => () => { const s = button.querySelector('span') || button; const was = s.dataset.was || s.textContent; s.dataset.was = was; s.textContent = word; setTimeout(() => { s.textContent = was; delete s.dataset.was; }, 1200); };
  const done = say(S.copied), failed = say(S.copyFailed);
  if (navigator.clipboard && window.isSecureContext) navigator.clipboard.writeText(text).then(done, failed);
  else { const t = document.createElement('textarea'); t.value = text; document.body.appendChild(t); t.select(); const ok = document.execCommand('copy'); t.remove(); (ok ? done : failed)(); }
}
function turnClick(e) {
  const code = e.target.closest('.ccopy');
  if (code) { copyText(code.closest('.code').dataset.copy, code); return; }
  const madeCopy = e.target.closest('.mcopy');
  if (madeCopy) { copyText(madeCopy.dataset.copy, madeCopy); return; }
  // Share (prose blocks): the iOS share sheet, to Mail or Messages. Closing the sheet is not an error.
  const share = e.target.closest('.cshare');
  if (share) { navigator.share({ text: share.closest('.code').dataset.copy }).catch(err => { if (err && err.name !== 'AbortError') alert(err.message || err); }); return; }
  const more = e.target.closest('.cmore');
  if (more) {
    const card = more.closest('.code'), open = card.classList.toggle('open');
    if (open) openCodes.add(card.dataset.key); else openCodes.delete(card.dataset.key);
    more.textContent = open ? S.fold : S.expand.replace('{n}', more.dataset.n);
    return;
  }
  const copy = e.target.closest('.copy');
  if (copy) { copyText(copy.closest('.turn')._text, copy); return; }
  // "Load again": the Mac looks for the answer's missing pictures again and saves what it finds; the chat redraws on the next poll.
  const reload = e.target.closest('.nopic .reload');
  if (reload && chatId) {
    const turn = (reload.closest('.turn').dataset.key || '').split('.')[0];
    reload.disabled = true; reload.textContent = S.reloading;
    api('/api/chat/' + encodeURIComponent(chatId) + '/pictures', { turn })
      .then(() => setTimeout(() => { lastChat = ''; poll(); }, 1500), err => alert(err.message))
      .finally(() => setTimeout(() => { reload.disabled = false; reload.textContent = S.reloadPicture; }, 3000));
    return;
  }
  const img = e.target.closest('.pics img');
  if (img && img.classList.contains('broken')) { picRetry(img, true); return; }
  if (img) showPicture(img);
}
$('turns').addEventListener('click', turnClick);
// The big view opens at once with the small picture already here and swaps in the original when it has come.
function showPicture(img) {
  const big = $('viewer').querySelector('img'), full = picFull(img.src);
  big.src = img.src; big.dataset.full = full;
  $('viewerSave').textContent = S.savePicture; $('viewer').classList.remove('hidden');
  if (viewerPre) viewerPre.src = '';
  const pre = viewerPre = new Image();
  let tries = 0;
  pre.onload = () => { if (big.dataset.full === full) big.src = full; };
  // Cut off: try again twice while the same picture is open; the small one stays meanwhile.
  pre.onerror = () => { if (++tries <= 2) setTimeout(() => { if (viewerPre === pre && big.dataset.full === full) pre.src = full + '&r=' + Date.now(); }, 3000 * tries); };
  pre.src = full;
}
let viewerPre = null;
// Closed before the original came: stop fetching it (on a slow link it holds the line the chat needs).
$('viewer').addEventListener('click', () => { $('viewer').classList.add('hidden'); if (viewerPre && !viewerPre.complete) viewerPre.src = ''; viewerPre = null; });
// Save in the big view: the share sheet (Save Image) where the page may use it, else a download into Files.
// Pressing and holding the picture also saves it, as before.
$('viewerSave').addEventListener('click', async e => {
  e.stopPropagation();
  const src = $('viewer').querySelector('img').dataset.full, name = 'picture-' + new Date().toISOString().slice(0, 19).replace(/[-:T]/g, '') + '.png';
  try {
    const res = await fetch(src);
    if (!res.ok || !(res.headers.get('Content-Type') || '').startsWith('image/')) throw new Error(S.noPicture + res.status);
    const blob = await res.blob(), file = new File([blob], name, { type: blob.type || 'image/png' });
    if (navigator.canShare && navigator.canShare({ files: [file] })) { await navigator.share({ files: [file] }); return; }
    const a = document.createElement('a'), url = URL.createObjectURL(blob);
    a.href = url; a.download = name; document.body.appendChild(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 10000);
  } catch (err) { if (err && err.name !== 'AbortError') alert(err.message || err); }
});

function bottomButton() {
  const box = $('chatScroll');
  $('toBottom').classList.toggle('gone', box.scrollHeight - box.scrollTop - box.clientHeight < 200);
}
function barLine(scroll, bar) { $(bar).classList.toggle('under', $(scroll).scrollTop > 6); }
// Whether the user is at the end, kept from their last scroll: a picture that loads later (or a released height)
// changes the height without a scroll, and the view then stays at the end instead of being left above it.
let pinned = true;
function holdEnd() { const box = $('chatScroll'); if (pinned && !returnPoint) box.scrollTop = box.scrollHeight; }
$('turns').addEventListener('load', e => { if (e.target.tagName === 'IMG') holdEnd(); }, true);
$('chatScroll').addEventListener('scroll', () => {
  const box = $('chatScroll'); pinned = box.scrollHeight - box.scrollTop - box.clientHeight < 90;
  bottomButton(); barLine('chatScroll', 'chatBar');
}, { passive: true });
$('listScroll').addEventListener('scroll', () => barLine('listScroll', 'listBar'), { passive: true });
$('toBottom').addEventListener('click', () => $('chatScroll').scrollTo({ top: 1e9, behavior: 'smooth' }));

function grow() { const t = $('text'); t.style.height = 'auto'; t.style.height = Math.min(t.scrollHeight, 160) + 'px'; canSend(); }
function canSend() { $('send').disabled = sending || (!$('text').value.trim() && !photos.length); }
$('text').addEventListener('input', () => { grow(); menuUpdate(); });

const composerViewport = window.visualViewport;
if (composerViewport && navigator.maxTouchPoints > 0) {
  let width = window.innerWidth, fullHeight = window.innerHeight;
  const updateKeyboard = () => {
    // resizes-content can shrink innerHeight too. Keep the largest height at this width and reset it on rotation.
    const nextWidth = window.innerWidth, height = window.innerHeight;
    fullHeight = nextWidth === width ? Math.max(fullHeight, height) : height;
    width = nextWidth;
    const visibleHeight = composerViewport.height * composerViewport.scale;
    document.body.classList.toggle('kbd', document.activeElement === $('text') &&
      visibleHeight > 0 && fullHeight - visibleHeight > 150);
  };
  composerViewport.addEventListener('resize', updateKeyboard);
  window.addEventListener('resize', updateKeyboard);
  $('text').addEventListener('focus', updateKeyboard);
  // Not at once: a tap on a footer button blurs the box at mousedown, and dropping the padding then would move the
  // button 22px before mouseup, so the click lands outside it. The keyboard's own resize also clears it.
  $('text').addEventListener('blur', () => setTimeout(updateKeyboard, 300));
}
// Tapping send keeps the keyboard up, like Messages; while a letter is still being composed the tap may blur the box
// so the IME commits it first.
let composing = false;
$('text').addEventListener('compositionstart', () => { composing = true; });
$('text').addEventListener('compositionend', () => { composing = false; });
$('send').addEventListener('mousedown', e => { if (!composing) e.preventDefault(); });

// The Mac message box's @ and "/" lists (RemoteChats.picks). @ (at the start or after a space, at most 24 letters back,
// on this line) lists the accounts this chat may call, narrowed as the Mac narrows (Mentions.matches); a first "/" lists
// the chat's ways, like Route.slashMenu. A tap puts "@name " or "/work " in; a picked account goes with the message
// (mentions), so alike names cannot be mixed up. Unlike the Mac, a space typed after a name no account starts with
// closes the @ list, so it does not cover the chat while the message goes on. Esc, or leaving the box, closes it.
let picks = { mentions: [], routes: [], draw: null }, picked = [], menu = null, menuIndex = 0, menuShut = null;
const draftPicked = {};
function setPicks(p) {
  picks = { mentions: (p && p.mentions) || [], routes: (p && p.routes) || [], draw: (p && p.draw) || null };
  if (menu || document.activeElement === $('text')) menuUpdate();
}
function mentionMatches(m, q) { return !q || m.keys.some(k => k.includes(q)) || m.names.some(n => n.startsWith(q) || q.startsWith(n)); }
function menuFind() {
  const t = $('text'), text = t.value, cursor = t.selectionStart;
  if (t.selectionEnd !== cursor) return null;
  let at = -1;
  for (let i = cursor - 1; i >= 0 && cursor - i <= 24; i--) { if (text[i] === '@') { at = i; break; } if (text[i] === '\n') break; }
  if (at >= 0 && (at === 0 || /\s/.test(text[at - 1]))) {
    const tail = text.slice(at);
    const after = picked.some(id => { const m = picks.mentions.find(x => x.id === id); return m && tail.startsWith('@' + m.label); });
    const q = text.slice(at + 1, cursor).toLowerCase();
    const list = after ? [] : picks.mentions.filter(m => mentionMatches(m, q)).slice(0, 9);
    if (list.length && (!/\s/.test(q) || list.some(m => m.keys[0].startsWith(q)))) return { kind: '@', at, end: cursor, list };
  }
  let start = 0;
  while (text[start] === ' ') start++;
  if (text[start] !== '/' || cursor <= start) return null;
  const q = text.slice(start + 1, cursor);
  if (/\s/.test(q) || (cursor < text.length && !/\s/.test(text[cursor]))) return null;
  const key = q.toLowerCase(), list = picks.routes.filter(r => r.words.some(w => w.startsWith(key)));
  if (picks.draw && ['draw', '그림'].some(w => w.startsWith(key))) list.push({ title: S.drawRow, word: 'draw', hint: S.drawHint });
  return list.length ? { kind: '/', at: start, end: cursor, list } : null;
}
// "/draw " typed first while the Mac has a picture model (picks.draw): its option panel in the list's place. A half-typed
// "--s" narrows the options (a tap or Tab fills the name); the Mac reads the rest (POST /api/draw/check, the parser that
// sends it) and says what would be drawn, or in red why not. Sending is not blocked. Folding is kept in this browser.
let drawFolded = localStorage.getItem('drawFolded') === '1', drawShut = false, drawSeen = { text: null, data: null }, drawTimer = null;
function drawReset() { drawShut = false; drawSeen = { text: null, data: null }; clearTimeout(drawTimer); }
function drawText() { const v = $('text').value, m = /^\s*\/(draw|그림)\s/i.exec(v); return picks.draw && m ? v.slice(m[0].length) : null; }
// `waiting`: an option written with its value still to come ("--steps "), left out of the reading so it is not red yet.
function drawRead(text) {
  const words = text.split(/\s+/).filter(Boolean), last = words[words.length - 1] || '', m = /^(?:--|—|–)([A-Za-z]*)$/.exec(last);
  const body = m ? text.slice(0, text.lastIndexOf(last)) : text;
  if (m && !/\s$/.test(text)) {
    const name = m[1].toLowerCase(), list = picks.draw.options.filter(o => o.name.startsWith(name));
    if (list.length && !(list.length === 1 && list[0].name === name && !list[0].value)) return { completions: list, body };
  }
  if (m && /\s$/.test(text)) {
    const name = m[1].toLowerCase(), aliases = { step: 'steps', ratio: 'ar', aspect: 'ar' };
    const o = picks.draw.options.find(x => x.name === (aliases[name] || name));
    if (o && o.value) return { completions: [], body, waiting: o };
  }
  return { completions: [], body: text };
}
// A panel button's settings replace those they would clash with (the Mac's DrawPanel.without).
function drawWithout(text, names, ratio, exactOnly) {
  let out = text;
  for (const n of names) out = out.replace(new RegExp('\\s(?:--|—|–)' + n + '(?:=|\\s+)' + (exactOnly ? '\\d+\\s*[x×X*]\\s*\\d+' : '\\S+'), 'gi'), '');
  return ratio ? out.replace(/^(\s*\/\S+\s+)\d+:\d+(\s+|$)/, '$1') : out;
}
function drawAsk(body) {
  body = photos.length + '\n' + body;      // a photo added or taken away reads again
  if (drawSeen.text === body) return;
  drawSeen = { text: body, data: drawSeen.data };
  clearTimeout(drawTimer);
  drawTimer = setTimeout(async () => {
    try { const data = await api('/api/draw/check', { text: '/draw ' + body.slice(body.indexOf('\n') + 1), room: chatId || undefined, attached: photos.length }); if (drawSeen.text === body) { drawSeen.data = data; renderMenu(); } } catch (err) {}
  }, 250);
}
function drawPanel() {
  const text = drawText();
  if (text === null || drawShut) return '';
  const d = picks.draw, r = drawRead(text), data = drawSeen.data || {};
  drawAsk(r.body);
  const ratio = (/^(\d+:\d+)\s/.exec(r.body + ' ') || [])[1], ar = [...r.body.matchAll(/(?:--|—|–)(?:ar|ratio)[ =](\d+:\d+)/g)].pop();
  const exact = /(?:--|—|–)size[ =]\d+\s*[x×X*]\s*\d+/i.test(r.body);
  const shape = exact ? '' : (ar && ar[1]) || (d.ratios.includes(ratio) ? ratio : '1:1');
  const row = (o, act) => '<button type="button" class="pick" ' + act + '="' + esc(o.typed) + '"><code class="oname">--' + esc(o.name) + '</code><span class="osum">' + esc(o.summary) + '</span><span class="pright">' + esc(o.range) + '</span></button>';
  let h = '<div class="dhead"><b>' + esc(d.title) + '</b><span class="dim">' + esc(d.model + ' · ' + S.drawDefault + '1:1 · ' + d.defaults) + '</span>' +
    '<button type="button" data-fold="1">' + esc(drawFolded ? S.drawOpen : S.drawFold) + '</button><button type="button" data-close="1">' + esc(S.drawClose) + '</button></div>';
  if (r.completions.length) h += r.completions.map(o => row(o, 'data-fill')).join('');
  else if (!drawFolded) {
    h += '<div class="dratios">' + esc(S.drawShape) + d.ratios.map(x => '<button type="button" class="' + (x === shape ? 'on' : '') + '" data-ratio="--ar ' + esc(x) + '">' + esc(x) + '</button>').join('') + '</div>';
    h += d.options.map(o => row(o, 'data-add')).join('');
    if (data.again) h += '<button type="button" class="pick" data-again="' + esc(data.again) + '"><span class="ptitle">↺ ' + esc(S.drawAgain) + '</span><code>' + esc(data.again) + '</code></button>';
    if (data.fromLast && !photos.length) h += '<button type="button" class="pick" data-from="--from last"><span class="ptitle">🖼 ' + esc(S.drawFrom) + '</span><code>--from last</code></button>';
    h += d.examples.map(x => '<div class="dex">' + esc(x) + '</div>').join('');
  }
  const errors = data.errors || [];
  if (drawSeen.data) h += '<div class="dread' + (errors.length ? ' bad' : '') + '">' + (errors.length ? errors.map(esc).join('<br>') : esc(S.drawReading + (data.preview || ''))) +
    (r.waiting && !errors.length ? '<br><span style="color:var(--dim)">--' + esc(r.waiting.name + ' · ' + r.waiting.range + ' · ' + r.waiting.value) + '</span>' : '') + '</div>';
  return h + '<div class="pickNote">' + esc(r.completions.length ? S.drawFill : S.drawNote) + '</div>';
}
function drawAdd(token, fill) {
  const t = $('text'), v = t.value;
  const base = fill ? v.replace(/\S+$/, '') : v + (v && !/\s$/.test(v) ? ' ' : '');
  t.value = base + token + (fill || token.endsWith(' ') ? '' : ' ');
  t.focus(); t.setSelectionRange(t.value.length, t.value.length); grow(); menuUpdate();
}
function menuUpdate() {
  if (drawText() === null) drawShut = false;
  const found = menuFind(), sig = found ? found.kind + found.at + ':' + $('text').value.slice(found.at, found.end) : null;
  if (!found || !menu || menu.sig !== sig) menuIndex = 0;
  if (sig !== menuShut) menuShut = null;   // closed by hand: shut until the word changes or goes
  menu = found && sig !== menuShut ? Object.assign(found, { sig }) : null;
  renderMenu();
}
function menuClose() { menuShut = menu ? menu.sig : null; menu = null; renderMenu(); }
function renderMenu() {
  const el = $('picker');
  if (menu && chipOpen) chipClose();
  const draw = menu ? '' : drawPanel();
  el.classList.toggle('hidden', !menu && !draw);
  if (!menu) { el.innerHTML = draw; return; }
  el.innerHTML = menu.list.map((item, i) => '<button type="button" class="pick' + (i === menuIndex ? ' on' : '') + '" data-i="' + i + '" role="option">' +
    (menu.kind === '@'
      ? '<span class="aidot"' + colorStyle(item.color) + '></span><span class="plabel">' + esc(item.label) + '</span><span class="pright">' + esc(item.usage || '') + '</span>'
      : '<span class="ptitle">' + esc(item.title) + '</span><code>/' + esc(item.word) + '</code><span class="pright">' + esc(item.hint) + '</span>') +
    '</button>').join('') + '<div class="pickNote">' + esc(S.pickOnce) + '</div>';
  const on = el.querySelector('.pick.on'); if (on && on.scrollIntoView) on.scrollIntoView({ block: 'nearest' });
}
function menuPick(i) {
  const t = $('text'), text = t.value, item = menu && menu.list[i];
  if (!item) return;
  const token = menu.kind === '@' ? '@' + item.label : '/' + item.word;
  if (menu.kind === '@' && !picked.includes(item.id)) picked.push(item.id);
  // Keep a space already there after the word instead of doubling it.
  const after = menu.end < text.length && /\s/.test(text[menu.end]), put = token + (after ? '' : ' ');
  t.value = text.slice(0, menu.at) + put + text.slice(menu.end);
  const caret = menu.at + put.length + (after ? 1 : 0);
  t.focus(); t.setSelectionRange(caret, caret);
  menu = null; menuShut = null; renderMenu(); grow();
}
// Pressing a row keeps the keyboard up (the box keeps focus); leaving the box closes the list.
$('picker').addEventListener('mousedown', e => e.preventDefault());
$('picker').addEventListener('click', e => {
  const d = e.target.closest('[data-add],[data-fill],[data-fold],[data-close],[data-ratio],[data-again],[data-from]');
  if (d && !menu) {
    if (d.dataset.fold) { drawFolded = !drawFolded; localStorage.setItem('drawFolded', drawFolded ? '1' : '0'); renderMenu(); }
    else if (d.dataset.close) { drawShut = true; renderMenu(); }
    else if (d.dataset.ratio || d.dataset.again) {
      const t = $('text');
      t.value = d.dataset.ratio ? drawWithout(drawWithout(t.value, ['ar', 'ratio', 'aspect'], true), ['size'], false, true)
        : drawWithout(t.value, ['ar', 'ratio', 'aspect', 'size', 'seed'], true);
      drawAdd(d.dataset.ratio || d.dataset.again, false);
    }
    else if (d.dataset.from) { $('text').value = drawWithout($('text').value, ['from'], false); drawAdd(d.dataset.from, false); }
    else drawAdd(d.dataset.add || d.dataset.fill, !!d.dataset.fill);
    return;
  }
  const b = e.target.closest('.pick'); if (b && menu) menuPick(+b.dataset.i);
});
$('text').addEventListener('blur', () => setTimeout(() => { if (document.activeElement !== $('text') && menu) menuClose(); }, 200));
$('text').addEventListener('click', menuUpdate);
$('text').addEventListener('keyup', e => { if (e.key.startsWith('Arrow') && !menu) menuUpdate(); });
// Return sends on a Mac, Shift+Return makes a line. An open @ or / list gets Return and Tab for selection.
const fineKeyboard = matchMedia('(hover: hover) and (pointer: fine)');
$('text').addEventListener('keydown', e => {
  if (e.defaultPrevented || e.isComposing || e.keyCode === 229 || e.metaKey || e.ctrlKey || e.altKey) return;
  if (!menu && drawText() !== null && !drawShut) {
    const r = drawRead(drawText());
    if (e.key === 'Tab' && !e.shiftKey && r.completions.length) { e.preventDefault(); drawAdd(r.completions[0].typed, true); return; }
    if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); drawShut = true; renderMenu(); return; }
  }
  if (!menu) {
    if (e.key === 'Enter' && !e.shiftKey && fineKeyboard.matches) {
      e.preventDefault();
      if (!$('send').disabled) $('send').click();
    }
    return;
  }
  const n = menu.list.length;
  if (e.key === 'ArrowDown') menuIndex = Math.min(menuIndex + 1, n - 1);
  else if (e.key === 'ArrowUp') menuIndex = Math.max(menuIndex - 1, 0);
  else if ((e.key === 'Enter' || e.key === 'Tab') && !e.shiftKey) { e.preventDefault(); menuPick(Math.min(menuIndex, n - 1)); return; }
  else if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); menuClose(); return; }
  else return;
  e.preventDefault(); renderMenu();
});
// The chips between + and send (RemoteChats.config, the Mac's account, model and thinking pickers): each opens its list
// above the box, and a tap saves the pick in the chat (POST /api/chat/<id>/configure), so the Mac's chips show it too.
// A new chat keeps its picks here (newPicks) and asks GET /api/chat/new for the lists that go with them; its first message
// takes them along (create's config). Hidden while the chat answers, as on the Mac. A tap outside closes the list.
let chipConfig = null, chipOpen = null, composerRequest = 0;
const newPicks = {};
function setConfig(c, working) {
  chipConfig = c || null;
  const el = $('chips'), show = !!chipConfig && !working;
  el.classList.toggle('hidden', !show);
  if (!show) { if (chipOpen) chipClose(); el.innerHTML = ''; el._sig = ''; return; }
  const sig = stable(chipConfig);
  if (el._sig !== sig) {
    el._sig = sig;
    const c = chipConfig, names = c.names || [];
    const who = names.length > 1 ? names[0] + ' +' + (names.length - 1) : names[0] || S.auto;
    el.innerHTML = '<button type="button" class="chip account' + (names.length ? ' on' : '') + '" data-chip="account" aria-label="' + esc(S.chipAccount) + '">' +
        (c.account ? '<span class="aidot"' + colorStyle(c.color) + '></span>' : ICON_PERSON) + '<span>' + esc(who) + '</span></button>' +
      '<button type="button" class="chip model' + (c.model ? ' on' : '') + '" data-chip="model" aria-label="' + esc(S.chipModel) + '"' + (c.modelOff ? ' disabled' : '') + '>' +
        ICON_CPU + '<span>' + esc(c.modelTitle) + '</span></button>' +
      '<button type="button" class="chip effort' + (c.effort ? ' on' : '') + '" data-chip="effort" aria-label="' + esc(S.chipEffort) + '"' + (c.effortOff ? ' disabled' : '') + '>' +
        ICON_BRAIN + '<span>' + esc(c.effortTitle) + '</span></button>';
  }
  if (chipOpen) renderChipMenu();
}
function chipRows() {
  const c = chipConfig;
  if (chipOpen === 'account') return { note: S.accountNote, rows: [{ id: '', label: S.autoAccount, on: !c.members.length }]
    .concat(picks.mentions.map(m => ({ id: m.id, label: m.label, color: m.color, right: m.usage, on: c.members.includes(m.id), dot: true }))) };
  if (chipOpen === 'model') {
    const note = [c.modelStatus, c.modelMissing && c.modelTitle + ' · ' + c.modelMissing].filter(Boolean).join(' · ');
    return { note: note || S.modelNote.replace('{name}', (c.names || [])[0] || ''),
      rows: [{ id: '', label: S.autoModel, on: !c.model }].concat(c.models.map(m => ({ id: m.id, label: m.title, on: c.model === m.id }))) };
  }
  return { note: S.effortNote, rows: [{ id: '', label: S.autoEffort, on: !c.effort }].concat(c.efforts.map(l => ({ id: l.id, label: l.title, on: c.effort === l.id }))) };
}
function renderChipMenu() {
  const el = $('chipMenu');
  if ((chipOpen === 'model' && chipConfig && chipConfig.modelOff) || (chipOpen === 'effort' && chipConfig && chipConfig.effortOff)) chipOpen = null;
  el.classList.toggle('hidden', !chipOpen || !chipConfig);
  if (!chipOpen || !chipConfig) { el.innerHTML = ''; return; }
  const list = chipRows();
  el.innerHTML = '<div class="pickNote">' + esc(list.note) + '</div>' + list.rows.map(r => '<button type="button" class="pick' + (r.on ? ' on' : '') + '" data-v="' + esc(r.id) + '" role="option">' +
    (r.dot ? '<span class="aidot"' + colorStyle(r.color) + '></span>' : '') + '<span class="plabel">' + esc(r.label) + '</span>' +
    (r.right ? '<span class="pright">' + esc(r.right) + '</span>' : '') + (r.on ? '<span class="check">✓</span>' : '') + '</button>').join('') +
    (chipOpen === 'model' && chipConfig.canRefreshModels ? '<button type="button" class="pick" data-refresh-models' +
      (chipConfig.modelLoading ? ' disabled' : '') + '>' + esc(S.refreshModels) + '</button>' : '');
}
function chipClose() { chipOpen = null; renderChipMenu(); }
function composerPath(key) {
  const q = new URLSearchParams(), p = newPicks[key] || {};
  if (newProject) q.set('project', newProject);
  for (const k of ['account', 'model', 'effort']) if (p[k]) q.set(k, p[k]);
  const query = q.toString();
  return '/api/chat/new' + (query ? '?' + query : '');
}
function loadComposer(key, refreshModels) {
  const request = ++composerRequest;
  const pending = refreshModels === undefined ? api(composerPath(key))
    : api('/api/chat/new/configure', { ...newPicks[key], project: newProject, refreshModels });
  return pending.then(p => {
    if (current !== key || request !== composerRequest) return;
    setPicks(p); setConfig(p.config, false);
    if (p.config && newPicks[key]) newPicks[key] = { account: p.config.account || '', model: p.config.model || '', effort: p.config.effort || '' };
    if (p.config?.modelLoading && chipOpen === 'model') {
      setTimeout(() => {
        if (current === key && request === composerRequest && chipOpen === 'model') loadComposer(key);
      }, 1000);
    }
  }, err => { if (refreshModels === true && current === key) alert(err.message); });
}
async function refreshModelMenu(force) {
  const account = chipConfig?.account, key = current, id = chatId;
  if (!chipConfig?.canRefreshModels || !account) return;
  if (!id) return loadComposer(key, force);
  try {
    await api('/api/chat/' + encodeURIComponent(id) + '/configure', { modelAccount: account, refreshModels: force });
  } catch (err) {
    if (force && current === key) alert(err.message);
  }
}
$('chips').addEventListener('click', e => {
  const b = e.target.closest('.chip'); if (!b || b.disabled) return;
  if (menu) menuClose();
  chipOpen = chipOpen === b.dataset.chip ? null : b.dataset.chip; renderChipMenu();
  if (chipOpen === 'model') refreshModelMenu(false);
});
$('chipMenu').addEventListener('click', async e => {
  const b = e.target.closest('.pick'); if (!b || !chipOpen) return;
  if (b.hasAttribute('data-refresh-models')) { refreshModelMenu(true); return; }
  const kind = chipOpen, value = b.dataset.v, key = current;
  const pick = kind === 'model' ? { model: value, modelAccount: chipConfig.account } : { [kind]: value };
  chipClose();
  if (chatId) {
    try { await api('/api/chat/' + encodeURIComponent(chatId) + '/configure', pick); } catch (err) { alert(err.message); }
    lastChat = ''; poll();
  } else if (key) {
    const p = newPicks[key] = newPicks[key] || {};
    p[kind] = value;
    if (kind === 'account') p.model = '';   // a model belongs to the account it was picked for
    loadComposer(key);
  }
});
document.addEventListener('click', e => { if (chipOpen && !e.target.closest('#chipMenu, #chips')) chipClose(); }, true);
$('toastText').textContent = S.dismissed; $('toastUndo').textContent = S.undo;
$('pick').addEventListener('click', () => $('file').click());
$('file').addEventListener('change', e => { const files = [...e.target.files]; e.target.value = ''; addPhotos(files); });
// Picked, dropped anywhere on the chat screen or pasted: the same way in, as thumbnails that go only with Send. Images
// only; a read-only chat takes none, and photos still shrinking when the chat changes are dropped.
function canAttach() { return !!current && document.body.classList.contains('open') && !$('box').classList.contains('hidden') && !$('footer').classList.contains('hidden'); }
let shrinking = 0;   // photos still being shrunk: they count toward the assistant's limit too (a pick and a paste at once)
async function addPhotos(files) {
  const key = current;
  for (const f of files) {
    if (!f || !/^image\//.test(f.type)) continue;
    if (key === 'assistant' && photos.length + shrinking >= 4) { alert(S.assistantPhotos); break; }   // AssistantLimits.pictures
    shrinking++;
    try { const p = await shrink(f); if (current === key) photos.push(p); } catch (_) {} finally { shrinking--; }
  }
  if (current === key) renderThumbs();
}
function hasFiles(e) { return !!e.dataTransfer && [...e.dataTransfer.types].includes('Files'); }
let dropDepth = 0;
function dropShown(on) {
  const zone = $('dropZone'), ok = canAttach();
  zone.classList.toggle('hidden', !on); zone.classList.toggle('no', !ok);
  $('dropTitle').textContent = ok ? S.dropPhoto : S.dropReadOnly; $('dropSub').textContent = ok ? S.dropAnywhere : '';
}
// enter/leave come for every child the drag crosses: counted, so the tint does not flicker.
$('chatView').addEventListener('dragenter', e => { if (!hasFiles(e)) return; e.preventDefault(); if (dropDepth++ === 0) dropShown(true); });
$('chatView').addEventListener('dragover', e => { if (!hasFiles(e)) return; e.preventDefault(); e.dataTransfer.dropEffect = canAttach() ? 'copy' : 'none'; });
$('chatView').addEventListener('dragleave', e => { if (!hasFiles(e)) return; if (--dropDepth <= 0) { dropDepth = 0; dropShown(false); } });
$('chatView').addEventListener('drop', e => {
  if (!hasFiles(e)) return;
  e.preventDefault(); dropDepth = 0; dropShown(false);
  if (canAttach()) addPhotos([...e.dataTransfer.files]);
});
// A file dropped anywhere else (the list) must not open it in place of the page.
for (const type of ['dragover', 'drop']) document.addEventListener(type, e => { if (hasFiles(e)) e.preventDefault(); });
// A copied photo pasted while the chat is open (the message box on the iPhone, anywhere on a Mac). Text pastes as usual.
document.addEventListener('paste', e => {
  if (!canAttach() || (e.target.closest && e.target.closest('input'))) return;
  const items = [...((e.clipboardData && e.clipboardData.items) || [])];
  const files = items.filter(i => i.kind === 'file' && /^image\//.test(i.type)).map(i => i.getAsFile()).filter(Boolean);
  if (!files.length) return;
  if (!items.some(i => i.kind === 'string' && i.type === 'text/plain')) e.preventDefault();
  addPhotos(files);
});
// Photos go as JPEG of at most 2048 px, so a 12 MP picture is a few hundred KB, not 5 MB.
function shrink(file) {
  return new Promise((ok, fail) => {
    const img = new Image(), url = URL.createObjectURL(file);
    img.onload = () => {
      const scale = Math.min(1, 2048 / Math.max(img.naturalWidth, img.naturalHeight));
      const c = document.createElement('canvas');
      c.width = Math.round(img.naturalWidth * scale); c.height = Math.round(img.naturalHeight * scale);
      c.getContext('2d').drawImage(img, 0, 0, c.width, c.height);
      URL.revokeObjectURL(url); ok(c.toDataURL('image/jpeg', 0.85));
    };
    img.onerror = () => { URL.revokeObjectURL(url); fail(); };
    img.src = url;
  });
}
function renderThumbs() {
  $('thumbs').innerHTML = photos.map((p, i) => '<div class="thumb"><img src="' + p + '"><button data-i="' + i + '">✕</button></div>').join('');
  canSend();
  if (drawText() !== null) renderMenu();   // the /draw reading depends on the photos in the box
}
$('thumbs').addEventListener('click', e => { const b = e.target.closest('button'); if (b) { photos.splice(+b.dataset.i, 1); renderThumbs(); } });
let lastAssistant = '', assistantLimit = 150, lastAssistantState = null, lastAssistantText = '';
// The Mac's "12-07 23:30 Night summary": today's date is left out.
function assistantNext(next) {
  const m = String(next || '').match(/^(\d\d)-(\d\d) (\d\d:\d\d) (.*)$/);
  if (!m) return next ? S.assistantNext + ' ' + next : '';
  const now = new Date(), today = +m[1] === now.getMonth() + 1 && +m[2] === now.getDate();
  return S.assistantNext + ' ' + (today ? '' : m[1] + '-' + m[2] + ' ') + m[3] + ' · ' + m[4];
}
function assistantDay(d) {
  const start = x => new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime();
  const days = Math.round((start(new Date()) - start(d)) / 86400000);
  return days === 0 ? S.assistantToday : days === 1 ? S.assistantYesterday
    : d.toLocaleDateString(document.documentElement.lang, { month: 'short', day: 'numeric', weekday: 'short' });
}
// A plan waiting for the user is a card with its buttons; a decided one folds into one gray line (tap for the details).
function assistantPlan(p, owner, action) {
  const label = k => S['assistant_' + k] || k, settings = p.mode === 'settings';
  const what = settings ? Object.keys(p.action || {}).sort().map(k => k + ': ' + p.action[k])
    : [p.done, ...Object.values(p.action || {}), ...(p.folders || [])];
  const kind = [label(p.mode), p.engine, p.project].filter(Boolean).join(' · ');
  const lines = what.filter(Boolean).map(l => '<div class="asub">' + esc(l) + '</div>').join('') + (p.why || p.tainted ? '<div class="asub' + (p.tainted ? ' warn' : '') + '">' +
    (p.tainted ? '⚠ ' + esc(S.assistantOutside) + (p.why ? ' · ' : '') : '') + esc(p.why || '') + '</div>' : '');
  if (p.state === 'proposed') {
    let buttons = '';
    if (owner && settings) buttons = action('plan/' + p.id + '/approve', S.assistantApply, 'allow') + action('plan/' + p.id + '/reject', S.assistantCancel, 'deny');
    else if (owner && p.mode === 'access') {
      // Irreversible: once only; blocked in the table: only Always (it changes the table).
      const a = p.action || {}, scopes = a.Irreversible ? ['once'] : a.Blocked ? ['always'] : ['once', 'today', 'always'];
      const names = { once: S.assistantOnce, today: S.assistantTodayOnly, always: S.assistantAlways };
      buttons = scopes.map(k => action('plan/' + p.id + '/approve/' + k, names[k], k === 'always' ? '' : 'allow')).join('') + action('plan/' + p.id + '/reject', S.assistantDecline, 'deny');
    } else if (owner) {
      const read = action('plan/' + p.id + '/approve/opinion', S.assistantReadOnly, p.mode === 'todo' ? 'deny' : 'allow');
      const work = action('plan/' + p.id + '/approve/work', S.assistantAsWork, p.mode === 'todo' ? 'allow' : 'deny');
      buttons = (p.mode === 'chat' ? read + work : p.mode === 'todo' ? work + read : action('plan/' + p.id + '/approve', S.assistantApprove, 'allow'))
        + action('plan/' + p.id + '/reject', S.assistantDecline, 'deny');
    }
    return '<div class="acard' + (p.tainted ? ' taint' : '') + '"><div class="atag">' + esc(label('proposed')) + '</div><b>' + esc(p.goal || kind) + '</b>' +
      '<div class="asub">' + esc(kind) + '</div>' + lines + (buttons ? '<div class="buttons">' + buttons + '</div>' : '') + '</div>';
  }
  const mark = p.state === 'rejected' ? '✕' : p.state === 'failed' ? '⚠' : p.state === 'started' ? '◷' : '✓';
  const head = [mark + ' ' + label(p.state), p.goal, p.access && label(p.access)].filter(Boolean).join(' · ');
  return '<details class="adone" data-open="' + esc(p.id) + '"><summary>' + esc(head) + '</summary><div class="asub">' + esc([kind, p.access && label(p.access)].filter(Boolean).join(' · ')) + '</div>' + lines +
    (p.result ? '<div class="asub">' + esc(p.result) + '</div>' : '') + '</details>';
}
function assistantWeb(m) {
  const w = m.web, sources = w.sources || [], skipped = w.skippedURLs || [], labels = [];
  if (w.searchCount || w.fetchCount || sources.length) labels.push(S.assistantWebCounts.replace('{search}', w.searchCount).replace('{fetch}', w.fetchCount));
  if (w.skippedCount) labels.push(S.assistantWebSkipped.replace('{n}', w.skippedCount));
  const label = '🔎 ' + esc(labels.join(' · '));
  if (!sources.length && !skipped.length) return '<div class="aweb"><span class="awebpill">' + label + '</span></div>';
  const rows = sources.map(s => {
    const title = esc(s.title || s.url);
    let href;
    try { const u = new URL(s.url); if (/^https?:$/.test(u.protocol) && u.hostname) href = u.href; } catch {}
    return '<div>' + (href ? '<a href="' + esc(href) + '" target="_blank" rel="noopener noreferrer">' + title + '</a>' : title)
      + '<small>' + esc(s.url) + '</small></div>';
  }).join('') + skipped.map(url => '<div><small>' + esc(url) + '</small></div>').join('') + (w.skippedCount > skipped.length ? '…' : '');
  return '<details class="aweb" data-open="web-' + esc(m.id) + '"><summary>' + label + '</summary><div class="awebsources">' + rows + '</div></details>';
}
function assistantTurn(m, state, action, day) {
  const el = document.createElement('div'), mine = m.kind === 'user';
  el.className = 'turn' + (mine ? ' mine' : '');
  el._text = m.forgotten ? '' : m.text || '';
  const at = m.at ? new Date(m.at) : null, time = at && !isNaN(at) ? String(at.getHours()).padStart(2, '0') + ':' + String(at.getMinutes()).padStart(2, '0') : '';
  const copy = el._text && m.kind !== 'link' && el._text !== '…' ? '<button class="copy">' + ICON_COPY + '<span>' + esc(S.copy) + '</span></button>' : '';
  // Forget is in the ⋯ menu, as it is in the Mac's right-click menu; not while the assistant answers. "어떻게 했는지"
  // opens the turn's record.
  el.dataset.mid = m.id;
  const items = (m.run ? '<button data-run="' + esc(m.run) + '" data-day="' + esc(m.runDay || '') + '">' + esc(S.assistantHow) + '</button>' : '') +
    action('forget/' + m.id, S.assistantForget);
  const more = state.owner && !m.forgotten && items ? '<button class="amore" aria-label="' + esc(S.assistantMore) + '">⋯</button><span class="amenu">' + items + '</span>' : '';
  const stamp = time ? '<span>' + esc(time) + '</span>' : '';
  let h = day ? '<div class="day">' + esc(day) + '</div>' : '';
  if (m.forgotten) h += '<div class="aforgot">' + esc(S.assistantForgotten) + (time ? ' · ' + esc(time) : '') + '</div>';
  else if (mine) {
    const pics = (m.pictures || []).map(id => '<img src="' + esc(picSrc('/api/assistant/picture/' + encodeURIComponent(id))) + '" loading="lazy" alt="">').join('');
    if (pics) h += '<div class="pics">' + pics + '</div>';
    if (m.text) h += '<div class="bubble">' + esc(m.text).replace(/\n/g, '<br>') + '</div>';
    h += '<div class="meta">' + stamp + copy + more + '</div>';
  }
  else {
    // As on the Mac: the name line only over what it said; "↳ Setting changed …" is one pill line (tap: all of it),
    // and a turn that said nothing ("…") shows only its chips.
    const spoken = ['assistant', 'brief', 'rule'].includes(m.kind) || (m.kind === 'note' && m.text !== '…');
    if (m.kind === 'brief') h += '<div class="apill">' + esc([S.assistantBrief, time].filter(Boolean).join(' · ')) + '</div>';
    if (spoken) h += '<div class="who"><span class="aidot" style="--cl:var(--accent);--cd:var(--accent)"></span>' + esc(state.name || S.assistant) +
      (m.engine ? ' <span class="model">' + esc(m.engine) + '</span>' : '') + '</div>';
    if (spoken && m.handoff) h += '<div class="aline"><span>↻ ' + esc(m.handoff) + '</span></div>';
    if (m.kind === 'link' && m.text) h += '<div class="aline"><span>' + esc(m.text.replace(/^↳ /, '')) + '</span></div>';
    else if (m.text && !(m.kind === 'note' && m.text === '…')) h += '<div class="md">' + markdown(m.text) + '</div>';
    if (m.research && m.research.removed > 0) h += '<div class="aline"><span>✂︎ ' + esc(S.assistantGoalRemoved.replace('{n}', m.research.removed)) + '</span></div>';
    if (m.web) h += assistantWeb(m);
    if (m.kind === 'plan' && m.plan) h += assistantPlan(m.plan, state.owner, action);
    if (m.kind === 'rule' && !m.decided) h += '<div class="acard"><div class="atag">' + esc(S.assistantRuleTag) + '</div>' + (state.owner ? '<div class="buttons">' +
      action('rule/' + m.id + '/add', S.assistantRule, 'allow') + action('rule/' + m.id + '/decline', S.assistantDecline, 'deny') + '</div>' : '') + '</div>';
    const chips = (m.chips || []).map(c => '<div>' + (c.kind === 'setting' ? '⚙︎' : ICON_BRAIN) + '<span>' + esc(c.text) + (c.undone ? ' · ' + esc(S.assistantUndone) : '') + '</span>' +
      (state.owner && !c.undone ? action((c.kind === 'setting' ? 'setting/' : 'fact/') + c.id + '/undo', S.assistantUndo) : '') + '</div>').join('');
    if (chips) h += '<div class="achips">' + chips + '</div>';
    if (state.owner && m.plan && m.plan.link && !/^(routine|todo|research):/.test(m.plan.link)) h += '<a class="alink" href="#c=' + encodeURIComponent(m.plan.link) + '">' + esc(S.assistantWork) + ' ›</a>';
    if (copy || stamp || more) h += '<div class="meta">' + copy + stamp + more + '</div>';
  }
  el.innerHTML = h;
  return el;
}
async function loadAssistant() {
  try {
    const state = await api('/api/assistant?limit=' + assistantLimit);
    if (current !== 'assistant') return;
    $('chatTitle').textContent = state.name || S.assistant;
    $('chatSub').textContent = [state.ownerName, state.working ? S.answering : assistantNext(state.next)].filter(Boolean).join(' · ');
    $('footer').classList.toggle('hidden', !state.enabled || !state.owner || !state.setup);
    // The board and the routines are behind the header's button (and the subtitle), not on top of the messages.
    // Routines alone keep it: an empty board must not hide the switches.
    // The engines tab is there on the host even while the assistant is off (the order only saves).
    const routines = state.routines || [], engines = state.engines || [];
    const panel = (state.enabled && (!!state.board || routines.length > 0)) || (state.owner && engines.length > 0);
    $('boardTool').classList.toggle('hidden', !panel); subTap(panel);
    if (!panel) boardShow(false);
    $('activityTool').classList.toggle('hidden', !state.enabled || !state.owner);
    $('activityTool').classList.toggle('live', !!state.live);
    lastLive = state.live ? state.live.id : '';
    $('boardText').textContent = state.board || '';
    // Routines, the next to run first (the Mac sorts them): on and off from here, the Mac's window edits them.
    // Drawn again only when they change and no switch waits for the Mac: the poll keeps the focus and the moved switch.
    const routineSig = stable(routines);
    if (routineSig !== lastRoutines && !$('boardRoutines').querySelector('.sw:disabled')) $('boardRoutines').innerHTML = routines.map(r =>
      '<div class="aroutine"><span>' + esc(r.name) + '<br><i>' + esc(r.when) + '</i></span>' + (r.fixed ? '<i>' + esc(S.assistantAlwaysOn) + '</i>'
        : '<button class="sw" role="switch" aria-checked="' + !!r.on + '" aria-label="' + esc(r.name) + '" data-routine="routine/' + esc(r.id) + '/' + (r.on ? 'off' : 'on') + '"></button>') + '</div>').join('');
    if (!$('boardRoutines').querySelector('.sw:disabled')) lastRoutines = routineSig;
    const engineSig = stable(engines) + state.floor;
    if (engineSig !== lastEngines && !$('boardEngines').querySelector('button:disabled[data-busy]')) {
      const id = g => esc(g.id), last = engines.length - 1;
      $('boardEngines').innerHTML = engines.map((g, i) => '<div class="aroutine"><span>' + esc((i + 1) + '. ' + g.name) + '<br><i>' + esc(engineLine(g)) + '</i></span>' +
        '<button class="aeng" data-engine="engine/' + id(g) + '/up" aria-label="' + esc(S.engineUp) + '"' + (i === 0 ? ' disabled' : '') + '>▲</button>' +
        '<button class="aeng" data-engine="engine/' + id(g) + '/down" aria-label="' + esc(S.engineDown) + '"' + (i === last ? ' disabled' : '') + '>▼</button>' +
        '<button class="sw" role="switch" aria-checked="' + !!g.on + '" aria-label="' + esc(g.name) + '" data-engine="engine/' + id(g) + '/' + (g.on ? 'off' : 'on') + '"></button></div>').join('') +
        (engines.length ? '<div class="aroutine"><span>' + esc(S.engineFloor.replace('{n}', state.floor)) + '</span>' +
          '<button class="aeng" data-engine="floor/' + Math.max(0, state.floor - 5) + '" aria-label="−5%">−</button>' +
          '<button class="aeng" data-engine="floor/' + Math.min(95, state.floor + 5) + '" aria-label="+5%">+</button></div><div class="note">' + esc(S.engineNote) + '</div>' : '');
      lastEngines = engineSig;
    }
    boardTabs({ routines: state.enabled && routines.length > 0, engines: !!state.owner && engines.length > 0, board: state.enabled && !!state.board });
    // Today's date too: past midnight "Today" moves to the day before.
    // The same answer object (a 304) has the same text: it is not serialized again every poll.
    if (state !== lastAssistantState) { lastAssistantState = state; lastAssistantText = stable(state.messages) + stable(state.silent || []) + stable(state.grants || []); }
    const signature = lastAssistantText + state.name + state.enabled + state.owner + state.setup + state.ownerURL + state.working + !!state.webResearchRunning + (state.research || []).map(r => r.id).join() + new Date().toDateString();
    if (signature === lastAssistant) return;
    const scroll = $('chatScroll'), bottom = !lastAssistant || scroll.scrollHeight - scroll.scrollTop - scroll.clientHeight < 100;
    lastAssistant = signature;
    if (!state.enabled) { $('turns').innerHTML = '<div class="note">' + esc(S.assistantOff) + '</div>'; return; }
    const host = state.ownerURL && /^https:\/\/[^/]+\.ts\.net\//i.test(state.ownerURL)
      ? '<p><a href="' + esc(state.ownerURL) + '">' + esc(S.assistantHost) + '</a></p>' : '';
    const action = (path, label, kind) => '<button' + (kind ? ' class="' + kind + '"' : '') + ' data-assistant="' + esc(path) + '">' + esc(label) + '</button>';
    const welcome = state.owner && !state.setup ? '<div class="note">' + esc(S.assistantSetup) + '</div>' : '';
    const more = state.messages.length === assistantLimit && assistantLimit < 2000 ? '<div class="note">' +
      action('older', S.showMore.replace('{n}', '150')) + '</div>' : '';
    // A redraw keeps the decided cards the user opened.
    const open = new Set([...$('turns').querySelectorAll('details[open][data-open]')].map(d => d.dataset.open));
    // Grants from access cards: one line each with its cancel (Settings → MCP on the Mac has the same list).
    const grants = (state.grants || []).length ? '<div class="note">' + esc(S.assistantGrants) + (state.grants || []).map(g =>
      '<div class="asub">' + esc(g.tool + ' · ' + g.title + ' · ~' + g.until) + ' ' + action('grant/' + g.id + '/cancel', S.assistantGrantCancel, 'deny') + '</div>').join('') + '</div>' : '';
    // Like the chat: a message is drawn again only when it (or what its buttons depend on) changed, so a new message
    // does not rebuild the whole lane, its markdown and its pictures every poll.
    const list = $('turns'), old = new Map([...list.children].filter(e => e.dataset.mid).map(e => [e.dataset.mid, e])), want = [];
    const head = document.createElement('div');
    head.innerHTML = host + welcome + grants + more;
    want.push(...head.childNodes);
    const common = [state.name, state.owner].join('|');
    list.classList.toggle('aworking', !!state.working);   // Forget hides while it answers, without drawing every message again
    let lastDay = '', silent = state.silent || [], next = 0;
    // Background work that did not speak to the user: one gray line between the messages (tap: the activity sheet there).
    const fold = before => {
      const all = [];
      while (next < silent.length && (!before || new Date(silent[next].at) < before)) all.push(silent[next++]);
      // One line per day, the day as the Mac counts it (its records are filed by the Mac's date).
      for (const day of [...new Set(all.map(r => r.day))]) {
        const group = all.filter(r => r.day === day), turns = group.filter(r => r.kind === 'turn');
        if (!turns.length) continue;
        const times = [actTime(group[0].at), actTime(group[group.length - 1].at)], checks = group.length - turns.length;
        const b = document.createElement('button');
        b.className = 'afold'; b.dataset.foldIds = group.map(r => r.id).join(','); b.dataset.foldDay = day;
        b.textContent = [times[0] === times[1] ? times[0] : times.join('–'), S.act_fold.replace('{n}', turns.length),
          checks ? S.act_checks.replace('{n}', checks) : ''].filter(Boolean).join(' · ') + ' ›';
        want.push(b);
      }
    };
    for (const m of state.messages) {
      const at = m.at ? new Date(m.at) : null, day = at && !isNaN(at) ? assistantDay(at) : '';
      if (at && !isNaN(at)) fold(at);
      const label = day && day !== lastDay ? day : '', sig = stable(m) + label + common;
      let el = old.get(m.id);
      if (!el || el._sig !== sig) {
        const fresh = assistantTurn(m, state, action, label);
        fresh._sig = sig;
        if (el) keepPictures(el, fresh);
        el = fresh;
      }
      want.push(el);
      if (day) lastDay = day;
    }
    fold(null);
    // One "조사 중 #n · 취소" per clean web run going now (cancel only from the host Mac's page).
    for (const run of (state.webResearchRunning ? state.research || [] : [])) {
      const research = document.createElement('div');
      research.className = 'awebresearch';
      research.innerHTML = '<span class="awebpill" role="status">' + esc(S.assistantWebResearching + ' #' + run.number) + ' · ' +
        (state.owner ? action('research/' + run.id + '/cancel', S.assistantCancel) : '<button disabled>' + esc(S.assistantCancel) + '</button>') + '</span>';
      want.push(research);
    }
    // Into place in order: kept messages stay where they are (no reload), the rest is put in or taken out.
    const keep = new Set(want);
    [...list.childNodes].forEach(n => { if (!keep.has(n)) n.remove(); });
    want.forEach((n, i) => { if (list.childNodes[i] !== n) list.insertBefore(n, list.childNodes[i] || null); });
    $('turns').querySelectorAll('details[data-open]').forEach(d => { if (open.has(d.dataset.open)) d.open = true; });
    if (bottom) scroll.scrollTop = 1e9;
    if (state.owner && state.messages.length) api('/api/assistant/seen', {}).catch(() => {});
  } catch (error) {
    if (current === 'assistant') $('hint').textContent = error.message;
  }
}
// One panel, two tabs [Routines | Board]; it opens on Routines. With only one of them the tabs hide and its title shows.
// Three tabs [Routines | Engines | Board], only those with something in them; one alone shows its title instead.
let boardTab = 'routines', lastRoutines = '', lastEngines = '', boardHave = {};
const BOARD_TABS = ['routines', 'engines', 'board'];
const boardTitleOf = t => t === 'board' ? S.assistantBoard : t === 'engines' ? S.assistantEngines : S.assistantRoutines;
function boardTabs(have) {
  if (have) boardHave = have;
  const shown = BOARD_TABS.filter(t => boardHave[t]), many = shown.length > 1;
  const tab = shown.includes(boardTab) ? boardTab : shown[0] || 'routines';
  $('boardTabs').hidden = !many;
  $('boardTabs').querySelectorAll('[data-tab]').forEach(b => { b.hidden = !boardHave[b.dataset.tab]; b.setAttribute('aria-selected', b.dataset.tab === tab ? 'true' : 'false'); b.tabIndex = b.dataset.tab === tab ? 0 : -1; });
  $('boardTitle').textContent = many ? '' : boardTitleOf(tab);
  $('boardTitle').hidden = many;
  $('boardRoutines').hidden = tab !== 'routines'; $('boardEngines').hidden = tab !== 'engines'; $('boardText').hidden = tab !== 'board';
}
function engineLine(g) {
  const state = g.signedOut ? S.engineLogin : g.left == null ? S.engineChecking : (g.below ? S.engineBelow : S.engineOn).replace('{n}', g.left);
  return (g.on ? '' : S.engineOff + ' · ') + state;
}
function boardShow(on) {
  if (on && $('boardPanel').classList.contains('hidden')) { boardTab = 'routines'; boardTabs(); }
  $('boardPanel').classList.toggle('hidden', !on); $('boardTool').setAttribute('aria-expanded', on ? 'true' : 'false');
  $('chatSub').setAttribute('aria-expanded', on ? 'true' : 'false');
}
function boardToggle(e) { e.stopPropagation(); boardShow($('boardPanel').classList.contains('hidden')); }
function subTap(on) {
  const sub = $('chatSub');
  sub.classList.toggle('tap', on);
  if (on) { sub.setAttribute('role', 'button'); sub.tabIndex = 0; } else { sub.removeAttribute('role'); sub.removeAttribute('tabindex'); sub.removeAttribute('aria-expanded'); }
}
$('boardTool').setAttribute('aria-label', S.assistantBoard);
$('boardTool').addEventListener('click', boardToggle);
$('chatSub').addEventListener('click', e => { if ($('chatSub').classList.contains('tap')) boardToggle(e); });
$('chatSub').addEventListener('keydown', e => { if ($('chatSub').classList.contains('tap') && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); boardToggle(e); } });
$('boardTabs').querySelectorAll('[data-tab]').forEach(b => { b.textContent = boardTitleOf(b.dataset.tab); });
$('boardTabs').addEventListener('click', e => {
  const b = e.target.closest('[data-tab]');
  if (!b) return;
  e.stopPropagation(); boardTab = b.dataset.tab; boardTabs();
});
$('boardTabs').addEventListener('keydown', e => {
  if (!['ArrowLeft', 'ArrowRight'].includes(e.key)) return;
  const shown = BOARD_TABS.filter(t => boardHave[t]), at = Math.max(0, shown.indexOf(boardTab));
  e.preventDefault(); boardTab = shown[(at + (e.key === 'ArrowRight' ? 1 : shown.length - 1)) % shown.length] || 'routines'; boardTabs();
  $('boardTabs').querySelector('[data-tab="' + boardTab + '"]').focus();
});
// 활동: the assistant's record in the bottom sheet, read only. One row per task; a row opens its course (why it woke,
// what it read, each tool's input and result, the result, a quiet one's unsent answer too). Kept on the host Mac.
const ACT_COLOR = { answered:'#0a84ff', brief:'#ffd60a', quiet:'#8e8e93', failed:'#ff453a', digest:'#bf5af2', running:'#30d158' };
let actData = null, actFilter = 'all', actHide = true, actMarked = new Set(), lastLive = '';
function actTime(iso) { const d = new Date(iso); return isNaN(d) ? '' : String(d.getHours()).padStart(2, '0') + ':' + String(d.getMinutes()).padStart(2, '0'); }
function actDay(iso) { const d = new Date(iso); return isNaN(d) ? '' : d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0'); }
function actDur(s) {
  if (!s) return '';
  if (s < 1) return s.toFixed(1) + S.act_sec;
  s = Math.round(s);
  return s < 60 ? s + S.act_sec : Math.floor(s / 60) + S.act_min + ' ' + (s % 60) + S.act_sec;
}
function actOutcome(r, live) { return r.outcome === 'running' ? (live ? S.act_running : S.act_stopped) : S['act_o_' + r.outcome] || r.outcome; }
function actDayName(day) {
  const today = actDay(new Date().toISOString()), y = new Date(); y.setDate(y.getDate() - 1);
  const short = day.slice(5).split('-').map(Number).join('/');
  return day === today ? S.assistantToday + ' (' + short + ')' : day === actDay(y.toISOString()) ? S.assistantYesterday + ' (' + short + ')' : day;
}
function actShown(r) {
  if (actHide && r.kind === 'digest' && !actMarked.has(r.id)) return false;
  return actFilter === 'all' || (actFilter === 'lane' && r.lane) || (actFilter === 'quiet' && r.outcome === 'quiet') || (actFilter === 'failed' && r.outcome === 'failed');
}
async function activityOpen(day, run, marked) {
  actMarked = new Set(marked || []);
  if (marked) actFilter = 'all';
  if (run) return activityRun(run, day);
  try {
    actData = await api('/api/assistant/activity' + (day ? '?day=' + encodeURIComponent(day) : ''));
    activityList();
  } catch (error) { alert(error.message); }
}
function activityList() {
  const d = actData || { runs: [] }, runs = d.runs || [];
  const base = runs.filter(r => !(actHide && r.kind === 'digest')), checks = runs.filter(r => r.kind === 'digest').length;
  const count = f => f === 'all' ? base.length : base.filter(r => f === 'lane' ? r.lane : r.outcome === f).length;
  let h = '<div class="actbar"><h3>' + esc(S.assistantActivity) + '</h3>' + (d.days && d.days.length ? '<select data-act-day aria-label="day">' +
    d.days.map(x => '<option value="' + esc(x) + '"' + (x === d.day ? ' selected' : '') + '>' + esc(actDayName(x)) + '</option>').join('') + '</select>' : '') + '</div>';
  if (!d.enabled) h += '<div class="note">' + esc(S.assistantOff) + '</div>';
  else if (!d.owner) h += '<div class="note">' + esc(S.act_notOwner) + '</div>';
  else {
    h += '<div class="actfilters">' + ['all', 'lane', 'quiet', 'failed'].map(f => '<button data-act-filter="' + f + '" class="' + (actFilter === f ? 'on' : '') +
      (f === 'failed' ? ' red' : '') + '">' + esc(S['act_' + f]) + ' ' + count(f) + '</button>').join('') + '</div>';
    if (checks) h += '<label class="actnote"><input type="checkbox" data-act-hide' + (actHide ? ' checked' : '') + '> ' + esc(S.act_hide.replace('{n}', checks)) + '</label>';
    if (d.flips) h += '<div class="actnote warn">' + esc(S.act_flips.replace('{n}', d.flips)) + '</div>';
    if (d.logging === false) h += '<div class="actnote">' + esc(S.act_off) + '</div>';
    const shown = runs.filter(actShown);
    h += shown.length ? shown.map(r => {
      const live = r.outcome === 'running' && lastLive === r.id;
      const said = /^\W*QUIET\W*$/i.test(r.answer || '') ? '' : String(r.answer || r.why || '').replace(/\*\*/g, '').split('\n')[0];
      const title = [actOutcome(r, live), r.kind === 'digest' ? (r.why || '') : said || (r.outcome === 'quiet' ? S.act_nothing : '')].filter(Boolean).join(' · ');
      const sub = [S['act_' + r.trigger] || r.trigger, r.engine, r.tools ? S.act_toolN.replace('{n}', r.tools) : '', live ? '' : actDur(r.seconds)].filter(Boolean).join(' · ');
      return '<button class="arow' + (actMarked.has(r.id) ? ' mark' : '') + '" data-act-run="' + esc(r.id) + '"><span class="adot" style="background:' +
        (live || r.outcome !== 'running' ? ACT_COLOR[r.outcome] || '#8e8e93' : '#8e8e93') + '"></span><span class="atime">' + esc(actTime(r.at)) + '</span><span class="amain"><b' +
        (r.outcome === 'failed' ? ' style="color:#ff453a"' : '') + '>' + esc(title) + '</b><small>' + esc(sub) +
        (r.held ? ' <i>' + esc(S.act_outside) + '</i>' : '') + (r.refused ? ' <i>' + esc(S.act_refused.replace('{n}', r.refused)) + '</i>' : '') + '</small></span></button>';
    }).join('') : '<div class="note">' + esc(S.act_empty) + '</div>';
  }
  sheetMenu = null; sheetItem = null;
  $('sheetBody').innerHTML = h;
  if (!sheetOpen) $('sheet').scrollTop = 0;
  sheetShow(true);
  const mark = $('sheetBody').querySelector('.arow.mark');
  if (mark) mark.scrollIntoView({ block: 'center' });
}
async function activityRun(id, day) {
  let r;
  try { r = await api('/api/assistant/run/' + encodeURIComponent(id) + '?day=' + encodeURIComponent(day || '')); } catch (error) { alert(error.message); return; }
  const live = r.outcome === 'running' && lastLive === r.id, label = actOutcome(r, live);
  const box = t => '<div class="abox">' + esc(t) + '</div>';
  const step = (c, title, body) => '<div class="astep" style="--c:' + c + '"><b>' + esc(title) + '</b>' + body + '</div>';
  const reads = r.kind === 'digest' ? (r.changes || []) : (r.reads || []);
  let woke = '<div>' + esc(r.reason) + '</div>' + (r.attempts || []).map(a => '<div class="red">' + esc(S.act_attempt + a) + '</div>').join('');
  if (r.payload && r.payload !== r.reason) woke += '<details><summary>' + esc(r.trigger === 'user' ? S.act_wrote : S.act_came) + '</summary><pre>' + esc(r.payload) + '</pre></details>';
  const read = reads.length ? (reads.length > 5 ? '<details><summary>' + esc(reads.slice(0, 3).join(' · ')) + ' <small>' + esc(S.act_more.replace('{n}', reads.length)) + '</small></summary><pre>' +
    esc(reads.join('\n')) + '</pre></details>' : box(reads.join('\n'))) : '<div class="asub">' + esc(S.act_none) + '</div>';
  const tools = (r.calls || []).length ? r.calls.map(t => '<details><summary>' + esc(t.name) + ' <small>' + esc(actTime(t.at) + ' · ' + actDur(t.seconds)) + '</small></summary>' +
    '<div class="kv">' + esc(S.act_input) + '</div><pre>' + esc(t.input) + '</pre><div class="kv">' + esc(S.act_output) + '</div><pre' + (t.failed ? ' class="bad"' : '') + '>' +
    esc(t.output || '—') + '</pre></details>').join('') : '<div class="asub">' + esc(r.kind === 'digest' ? S.act_judge : S.act_none) + '</div>';
  let result = '';
  if (r.outcome === 'running') result = '<div class="asub">' + esc(live ? S.act_running : S.act_interrupted) + '</div>';
  else if (r.outcome === 'quiet') result = '<div>' + esc(S.act_silent) + '</div>' + (r.answer && !/^\W*QUIET\W*$/i.test(r.answer) ? '<div class="kv">' + esc(S.act_unsent) + '</div>' + box(r.answer)
    : '<div class="asub">' + esc(S.act_quietWord) + '</div>');
  else if (r.outcome === 'failed') result = '<div class="red">' + esc(r.why || '') + '</div>' + (r.answer ? box(r.answer) : '');
  else if (r.outcome === 'digest') result = (r.why ? '<div>' + esc(r.why) + '</div>' : '') + ((r.facts || []).length ? box(r.facts.map(f => '• ' + f).join('\n')) : '<div class="asub">' + esc(S.act_noFacts) + '</div>');
  else result = (r.answer ? box(r.answer) : '') + (r.message ? '<button class="actback" data-act-msg="' + esc(r.message) + '">' + esc(S.act_seeAnswer) + '</button>' : '');
  const left = (r.left || []).map(x => x.label + ' ' + x.count).join(' · ');
  $('sheetBody').innerHTML = '<button class="actback" data-act-back="' + esc(day || '') + '">‹ ' + esc(S.assistantActivity) + '</button>' +
    '<h3>' + esc(actTime(r.at) + ' ' + (S['act_' + r.trigger] || r.trigger) + ' → ' + label) + '</h3><div class="ssub">' +
    esc([r.engine, actDur(r.seconds)].filter(Boolean).join(' · ')) + (r.held ? ' · <span style="color:var(--warn)">' + esc(S.act_outside) + '</span>' : r.outside ? ' · ' + esc(S.act_outside_read) : '') + '</div>' +
    '<div class="asteps">' + step('#bf5af2', '1 ' + S.act_woke, woke) + step('#64d2ff', '2 ' + S.act_read, read) +
    step('#30d158', '3 ' + S.act_tools + ' (' + (r.calls || []).length + ')', tools) + step(ACT_COLOR[r.outcome] || '#8e8e93', '4 ' + S.act_result + ' · ' + label, result) + '</div>' +
    '<div class="actfoot">' + (left ? esc(S.act_left + ': ' + left) + '<br>' : '') + esc(S.act_where) + '</div>';
  sheetMenu = null; sheetItem = null;
  $('sheet').scrollTop = 0;
  sheetShow(true);
}
$('activityTool').setAttribute('aria-label', S.assistantActivity);
$('activityTool').addEventListener('click', e => { e.stopPropagation(); boardShow(false); activityOpen('', null); });
$('sheetBody').addEventListener('click', e => {
  const row = e.target.closest('[data-act-run]');
  if (row) { activityRun(row.dataset.actRun, actData && actData.day); return; }
  const filter = e.target.closest('[data-act-filter]');
  if (filter) { actFilter = filter.dataset.actFilter; activityList(); return; }
  const back = e.target.closest('[data-act-back]');
  if (back) { if (actData) activityList(); else activityOpen(back.dataset.actBack, null); return; }
  const msg = e.target.closest('[data-act-msg]');
  if (msg) {
    sheetShow(false);
    const el = $('turns').querySelector('[data-mid="' + CSS.escape(msg.dataset.actMsg) + '"]');
    if (el) el.scrollIntoView({ block: 'center' });
  }
});
$('sheetBody').addEventListener('change', e => {
  if (e.target.matches('[data-act-hide]')) { actHide = e.target.checked; activityList(); }
  if (e.target.matches('[data-act-day]')) { actMarked = new Set(); activityOpen(e.target.value, null); }
});
$('chatScroll').addEventListener('click', () => boardShow(false));
$('boardRoutines').addEventListener('click', async e => {
  const b = e.target.closest('[data-routine]');
  if (!b || current !== 'assistant') return;
  e.stopPropagation();
  // The switch moves at once; a refusal puts it back.
  const was = b.getAttribute('aria-checked');
  b.disabled = true; b.setAttribute('aria-checked', was === 'true' ? 'false' : 'true');
  try { await api('/api/assistant/' + b.dataset.routine, {}); b.disabled = false; lastAssistant = ''; lastRoutines = ''; await loadAssistant(); }
  catch (error) { alert(error.message); b.disabled = false; b.setAttribute('aria-checked', was); lastRoutines = ''; }
});
// Engines: up, down, on and off, the floor ±5 — saved on the host Mac at once (logged there with an undo).
$('boardEngines').addEventListener('click', async e => {
  const b = e.target.closest('[data-engine]');
  if (!b || current !== 'assistant' || b.disabled) return;
  e.stopPropagation();
  const was = b.getAttribute('aria-checked');
  b.disabled = true; b.dataset.busy = '1';
  if (was !== null) b.setAttribute('aria-checked', was === 'true' ? 'false' : 'true');
  try { await api('/api/assistant/' + b.dataset.engine, {}); }
  catch (error) { alert(error.message); if (was !== null) b.setAttribute('aria-checked', was); }
  b.disabled = false; delete b.dataset.busy; lastEngines = ''; lastAssistant = ''; await loadAssistant();
});
$('turns').addEventListener('click', async e => {
  const dots = e.target.closest('.amore');
  if (dots && current === 'assistant') {
    const meta = dots.parentElement, opening = !meta.classList.contains('open');
    $('turns').querySelectorAll('.meta.open').forEach(x => x.classList.remove('open'));
    meta.classList.toggle('open', opening);
    return;
  }
  const chip = e.target.closest('.achips > div, .aline');
  if (chip && !e.target.closest('button')) { chip.classList.toggle('full'); return; }
  const how = e.target.closest('[data-run]');
  if (how && current === 'assistant') { how.closest('.meta').classList.remove('open'); activityOpen(how.dataset.day, how.dataset.run); return; }
  const folded = e.target.closest('[data-fold-ids]');
  if (folded && current === 'assistant') { activityOpen(folded.dataset.foldDay, null, folded.dataset.foldIds.split(',')); return; }
  const button = e.target.closest('[data-assistant]');
  if (!button || current !== 'assistant') return;
  const path = button.dataset.assistant;
  if (path === 'older') { assistantLimit = Math.min(2000, assistantLimit + 150); await loadAssistant(); return; }
  if (path.startsWith('forget/') && !confirm(S.assistantForget + '?')) return;
  button.disabled = true;
  try { await api('/api/assistant/' + path, {}); lastAssistant = ''; await loadAssistant(); }
  catch (error) {
    // An undo whose setting changed again since asks once more, then insists.
    if (path.startsWith('setting/') && path.endsWith('/undo') && error.status === 409 && confirm(error.message + '\n' + S.assistantAgain)) {
      try { await api('/api/assistant/' + path + '/force', {}); lastAssistant = ''; await loadAssistant(); return; } catch (again) { alert(again.message); }
    } else alert(error.message);
    button.disabled = false;
  }
});
// Stop and "Send now", as the Mac's message box has them (POST /api/chat/<id>/stop and /flush). No question first, like the
// Mac: the button only shows while the chat answers. Assistant chats stop on their own lane chip.
let stopBusy = false;
function setStop(data) {
  $('stepStop').classList.toggle('hidden', !data.canStop || chatId !== data.id);
  $('stepStop').disabled = stopBusy || !!data.stopping;
  $('stepStop').textContent = data.stopping ? S.stopping : S.stop;
  const live = !data.readOnly && chatId === data.id, queued = live ? data.queued || 0 : 0;
  $('stop').classList.toggle('hidden', !live || !data.working);
  $('stop').disabled = stopBusy || !!data.stopping;
  $('queueBar').classList.toggle('hidden', !queued);
  $('queueText').textContent = S.queuedCount.replace('{n}', queued);
  $('sendNow').textContent = data.working ? S.stopSendNow : S.sendNow;
  $('sendNow').disabled = stopBusy;
}
async function stopAction(what) {
  const id = chatId;
  if (!id || stopBusy) return;
  stopBusy = true; $('stepStop').disabled = true; $('stop').disabled = true; $('sendNow').disabled = true;
  if (what === 'stop') $('hint').textContent = S.stopping;
  try { await api('/api/chat/' + encodeURIComponent(id) + '/' + what, {}); }
  catch (e) { alert(S.failed + ': ' + e.message); }
  stopBusy = false; lastChat = '';
  if (id === chatId && cache[id]) { const d = cache[id]; $('hint').textContent = d.working ? (d.stopping ? S.stopping : S.answering) : ''; setStop(d); }
  poll();
}
$('stepStop').addEventListener('click', () => {
  if (confirm(S.stopStep)) stopAction('stop');
});
$('stop').addEventListener('click', () => stopAction('stop'));
$('sendNow').addEventListener('click', () => stopAction('flush'));

// A new chat is made on the Mac only when its first message goes; the page then stays on it as `#c=<id>`.
$('send').addEventListener('click', async () => {
  const key = current, text = $('text').value.trim();
  if (!key || sending || (!text && !photos.length)) return;
  sending = true; canSend();
  const ref = replyDrafts.get(key); let created = null;
  const sent = photos.slice(), images = sent.map(p => p.split(',')[1]);
  const mentions = picked.filter(id => { const m = picks.mentions.find(x => x.id === id); return m && text.includes('@' + m.label); });
  try {
    if (key === 'assistant') await api('/api/assistant/send', { text, images });
    else if (chatId) await api('/api/chat/' + encodeURIComponent(chatId) + '/send', { text, images, mentions, replyTo:replyPayload(ref) });
    else {
      const made = await api('/api/chat/new', { text, images, project: newProject || undefined, mentions, config: newPicks[key] || undefined });
      if (current === key) {
        drafts[key] = ''; delete newPicks[key];
        created = made.id; chatId = made.id; current = made.id; opened = false;
        history.replaceState(null, '', location.pathname + location.search + '#c=' + encodeURIComponent(made.id));
      }
    }
    if (replyDrafts.get(key) === ref) replyDrafts.delete(key);
    if (current !== key && drafts[key]?.trim() === text) drafts[key] = '';
    if (current === key || (created && current === created)) {
      drawReplyBar(); clearReturn();
      // Photos added and words typed while it was sending (the keyboard stays up) stay for the next message.
      if ($('text').value.trim() === text) $('text').value = '';
      drafts[current] = $('text').value; photos = photos.filter(p => !sent.includes(p)); picked = []; draftPicked[current] = []; drawReset(); menuClose(); renderThumbs(); grow();
      lastChat = ''; setTimeout(() => { $('chatScroll').scrollTop = 1e9; }, 60);
    }
  } catch (e) { alert(S.failed + ': ' + e.message); }
  sending = false; canSend(); poll();
});

$('back').addEventListener('click', back);
$('backText').textContent = S.list;
$('text').placeholder = S.message;
$('q').placeholder = S.search;
$('qCancel').textContent = S.cancel;
$('pick').setAttribute('aria-label', S.photo);
$('send').setAttribute('aria-label', S.send);
$('stop').setAttribute('aria-label', S.stop);
$('toBottom').setAttribute('aria-label', S.toBottom);
$('compose').setAttribute('aria-label', S.newChat);
$('notesTool').setAttribute('aria-label', S.notes);
$('notesTitle').textContent = S.notes; $('notesDone').textContent = S.notesDone; $('notesBack').textContent = '‹ ' + S.notesBack;
$('notesAdd').setAttribute('aria-label', S.noteNew); $('noteTitle').placeholder = S.noteTitleHint; $('notesText').setAttribute('aria-label', S.noteText);
$('noteEdit').textContent = S.noteEdit; $('notesHint').textContent = S.notesHint;

// Back by swiping right anywhere on the chat: the chat follows the finger, the list comes along under it, and letting
// go past a third of the screen (or with a flick) goes back; less springs back. Swiping left brings the notes in the
// same way. Not from rows that scroll sideways (code, tables, photos), and in Safari not from the edges, which are
// Safari's own back and forward swipes.
let drag = null;
const shadeMax = () => parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--shade')) || .14;
$('chatView').addEventListener('touchstart', e => {
  drag = null;
  if (!current || e.touches.length !== 1 || !$('viewer').classList.contains('hidden')) return;
  const t = e.touches[0];
  if (!standalone && t.clientX < 24) return;
  if (e.target.closest('.code, .tablewrap, #thumbs, textarea, a, .pics, button') || !getSelection().isCollapsed) return;
  drag = { x: t.clientX, y: t.clientY, on: false, dx: 0, lastX: t.clientX, lastT: e.timeStamp, v: 0, notes: false,
           edge: !standalone && t.clientX > innerWidth - 24 };
}, { passive: true });
$('chatView').addEventListener('touchmove', e => {
  if (!drag) return;
  const t = e.touches[0], dx = t.clientX - drag.x, dy = t.clientY - drag.y;
  if (!drag.on) {
    if (Math.abs(dx) < 10 && Math.abs(dy) < 10) return;
    if (dx > 0 && Math.abs(dx) > Math.abs(dy) * 1.4) {
      drag.on = true; document.body.classList.add('dragging');
      if (document.activeElement && document.activeElement.blur) document.activeElement.blur();
    } else if (dx < 0 && -dx > Math.abs(dy) * 1.4 && notesChat && !drag.edge) {
      drag.on = true; drag.notes = true; document.body.classList.add('ndrag');
      if (document.activeElement && document.activeElement.blur) document.activeElement.blur();
    } else { drag = null; return; }
  }
  e.preventDefault();
  if (drag.notes) { notesFollow(drag, t, e.timeStamp, Math.max(-notesWidth(), Math.min(0, dx)) + notesWidth()); return; }
  const w = innerWidth, x = Math.max(0, dx);
  drag.v = (t.clientX - drag.lastX) / Math.max(1, e.timeStamp - drag.lastT); drag.lastX = t.clientX; drag.lastT = e.timeStamp; drag.dx = x;
  $('chatView').style.transform = 'translateX(' + x + 'px)';
  $('listView').style.transform = 'translateX(' + (-30 + 30 * x / w) + '%)';
  $('shade').style.opacity = shadeMax() * (1 - x / w);
}, { passive: false });
function endDrag() {
  const d = drag; drag = null;
  if (!d || !d.on) return;
  if (d.notes) { notesLetGo(d, d.x0 < notesWidth() * 0.67 || (d.v < -0.45 && d.x0 < notesWidth() - 30)); return; }
  document.body.classList.remove('dragging');
  $('chatView').style.transform = ''; $('listView').style.transform = ''; $('shade').style.opacity = '';
  if (d.dx > innerWidth * 0.33 || (d.v > 0.45 && d.dx > 30)) back();
}
$('chatView').addEventListener('touchend', endDrag, { passive: true });
$('chatView').addEventListener('touchcancel', endDrag, { passive: true });

// The notes: the bar's button or a swipe to the left brings them in; Done, a tap on the shade, Esc or a swipe to the
// right takes them away. They are the Mac's sticky notes for this chat: the list comes with the chat ("noteList"), a card
// opens one note (GET /api/chat/<id>/notes/<n>) with the lines an AI wrote in blue and its history, each change with Undo.
// Typing is saved on the Mac half a second after the last key (POST /api/chat/<id>/notes/<n>) and right away when the note
// closes or the chat changes. A poll does not replace what is being typed or saved.
let notesOpen = false, notesChat = null, notesDirty = false, notesBusy = 0, notesTimer = null, notesAt = 0;
let notesList = [], noteId = null, noteData = null, noteWriting = false;
const notesWidth = () => $('notes').offsetWidth || Math.min(innerWidth * 0.88, 400);
function notesShow(on) {
  notesOpen = on;
  document.body.classList.toggle('notes', on);
  $('notes').setAttribute('aria-hidden', on ? 'false' : 'true');
  if (!on) { for (const f of ['notesText', 'noteTitle']) if (document.activeElement === $(f)) $(f).blur(); notesSave(); }
}
function noteWhen(ms) {
  const s = (Date.now() - ms) / 1000;
  if (s < 60) return S.noteJust;
  if (s < 3600) return S.noteMin.replace('{n}', Math.floor(s / 60));
  const d = new Date(ms), now = new Date();
  return d.toDateString() === now.toDateString() ? d.toTimeString().slice(0, 5) : (d.getMonth() + 1) + '/' + d.getDate();
}
function notesFrom(data) {
  $('notesTool').classList.toggle('hidden', !data.id || !!data.step);
  if (data.step) { notesChat = null; return; }
  if (data.id !== notesChat) { notesChat = data.id; notesDirty = false; noteId = null; noteData = null; $('notesState').textContent = ''; notesView(); }
  notesList = data.noteList || [];
  if (noteId === null) { notesRender(); return; }
  const row = notesList.find(n => n.id === noteId);
  if (row && noteData && row.version !== noteData.version && !notesDirty && !notesBusy && !noteTyping() && Date.now() - notesAt > 3000) noteLoad(noteId);
}
const noteTyping = () => document.activeElement === $('notesText') || document.activeElement === $('noteTitle');
function notesView() {
  const one = noteId !== null;
  $('notesList').classList.toggle('hidden', one); $('notesOne').classList.toggle('hidden', !one);
  $('notesBack').classList.toggle('hidden', !one); $('notesTitle').classList.toggle('hidden', one); $('notesAdd').classList.toggle('hidden', one);
}
function notesRender() {
  $('notesList').innerHTML = notesList.length ? notesList.map(n =>
    '<div class="ncard nt-' + esc(n.tint) + (n.done ? ' done' : '') + '" data-note="' + n.id + '"><b>' + (n.done ? '✓ ' : '') + esc(n.title) + (n.pinned ? ' · ' + esc(S.notePin) : '') + '</b>' +
    '<div class="np">' + esc(n.preview) + '</div><small>' + esc(noteWhen(n.at)) + ' · ' + esc(n.ai ? 'AI' : S.noteMe) + '</small></div>').join('')
    : '<div class="nhint">' + esc(S.notesEmpty) + '</div>';
}
$('notesList').addEventListener('click', e => { const card = e.target.closest('[data-note]'); if (card) noteOpen(+card.dataset.note); });
async function noteLoad(id) {
  try { const data = await api('/api/chat/' + encodeURIComponent(notesChat) + '/notes/' + id); if (id === noteId) { noteData = data; noteRender(); } }
  catch (_) { if (id === noteId) { noteId = null; notesView(); notesRender(); } }
}
function noteOpen(id, writing) { noteId = id; noteData = null; noteWriting = !!writing; notesView(); $('noteLines').innerHTML = ''; noteLoad(id); }
function noteRender() {
  const n = noteData; if (!n) return;
  if (!noteTyping() && !notesDirty) { $('noteTitle').value = n.title; $('notesText').value = n.text; }
  $('noteMeta').textContent = S.noteLast + (n.ai ? n.by : S.noteMe) + ' · ' + noteWhen(n.at);
  $('noteLines').innerHTML = n.lines.map(l => '<div class="nline' + (l.by ? ' ai' : '') + '">' + (l.by ? '<small>AI ' + new Date(l.at).toTimeString().slice(0, 5) + '</small>' : '') + esc(l.text) + '</div>').join('');
  $('noteLines').classList.toggle('hidden', noteWriting); $('notesText').classList.toggle('hidden', !noteWriting);
  $('noteEdit').textContent = noteWriting ? S.noteView : S.noteEdit;
  $('noteFinish').textContent = n.status === 'done' ? S.noteUndone : S.noteDone;
  $('noteTitle').readOnly = $('notesText').readOnly = !!n.readOnly;
  $('noteHistory').innerHTML = '<div class="nmeta">' + esc(S.noteHistory) + '</div>' + n.history.map(h =>
    '<div class="nhist"><div>' + esc((h.ai ? 'AI' : S.noteMe) + ' ' + new Date(h.at).toTimeString().slice(0, 5) + ' · ' + h.summary) + '</div>' +
    (n.readOnly ? '' : '<button data-undo="' + h.id + '">' + esc(S.noteUndo) + '</button>') + '</div>').join('');
}
async function notePost(body, path) {
  const id = noteId; notesBusy++;
  try { await api('/api/chat/' + encodeURIComponent(notesChat) + '/notes/' + id + (path || ''), body); notesAt = Date.now(); if (id === noteId) noteLoad(id); }
  catch (e) { $('notesState').textContent = e.message || S.notesFailed; }
  notesBusy--;
}
async function notesSave() {
  clearTimeout(notesTimer);
  if (!notesDirty || !notesChat || noteId === null) return;
  const id = noteId, text = $('notesText').value, title = $('noteTitle').value;
  notesDirty = false; notesBusy++; $('notesState').textContent = S.notesSaving;
  try { await api('/api/chat/' + encodeURIComponent(notesChat) + '/notes/' + id, { text, title }); if (id === noteId) $('notesState').textContent = S.notesSaved; }
  catch (_) { if (id === noteId) { notesDirty = true; $('notesState').textContent = S.notesFailed; } }
  notesBusy--; notesAt = Date.now();
}
// Leaving the chat (another chat, the list or a new chat): what was typed is saved and the notes go, without sliding.
function notesLeave() {
  notesSave();
  if (notesOpen) {
    document.body.classList.add('ninstant'); notesShow(false);
    requestAnimationFrame(() => requestAnimationFrame(() => document.body.classList.remove('ninstant')));
  }
  notesChat = null; noteId = null; noteData = null; notesView(); $('notesText').value = ''; $('notesState').textContent = ''; $('notesTool').classList.add('hidden');
}
$('notesBack').addEventListener('click', async () => { await notesSave(); noteId = null; noteData = null; notesView(); notesRender(); $('notesState').textContent = ''; });
$('notesAdd').addEventListener('click', async () => {
  if (!notesChat) return;
  try { const made = await api('/api/chat/' + encodeURIComponent(notesChat) + '/notes/new', { title: S.noteNew, text: '' }); noteOpen(made.id, true); }
  catch (e) { $('notesState').textContent = e.message || S.notesFailed; }
});
$('noteEdit').addEventListener('click', () => { if (noteWriting) notesSave(); noteWriting = !noteWriting; noteRender(); if (noteWriting) $('notesText').focus(); });
$('noteFinish').addEventListener('click', () => noteData && notePost({ status: noteData.status === 'done' ? 'active' : 'done' }));
$('noteHistory').addEventListener('click', e => { const b = e.target.closest('[data-undo]'); if (b) notePost({ undo: +b.dataset.undo }, '/undo'); });
// While a finger drags the notes: x is how far they are from open (0 open … width closed).
function notesFollow(d, t, time, x) {
  d.v = (t.clientX - d.lastX) / Math.max(1, time - d.lastT); d.lastX = t.clientX; d.lastT = time; d.x0 = x;
  $('notes').style.transform = 'translateX(' + x + 'px)';
  $('notesShade').style.opacity = shadeMax() * (1 - x / notesWidth());
}
function notesLetGo(d, open) {
  document.body.classList.remove('ndrag');
  $('notes').style.transform = ''; $('notesShade').style.opacity = '';
  notesShow(open);
}
$('notesTool').addEventListener('click', () => notesShow(!notesOpen));
$('notesDone').addEventListener('click', () => notesShow(false));
$('notesShade').addEventListener('click', () => notesShow(false));
for (const f of ['notesText', 'noteTitle']) $(f).addEventListener('input', () => {
  notesDirty = true; $('notesState').textContent = '';
  clearTimeout(notesTimer); notesTimer = setTimeout(notesSave, 500);
});
// A swipe to the right on the open notes (not while typing in them) takes them away the same way.
let ndrag = null;
for (const el of ['notes', 'notesShade']) {
  $(el).addEventListener('touchstart', e => {
    ndrag = null;
    if (!notesOpen || e.touches.length !== 1 || document.activeElement === $('notesText')) return;
    const t = e.touches[0];
    ndrag = { x: t.clientX, y: t.clientY, on: false, lastX: t.clientX, lastT: e.timeStamp, v: 0, x0: 0 };
  }, { passive: true });
  $(el).addEventListener('touchmove', e => {
    if (!ndrag) return;
    const t = e.touches[0], dx = t.clientX - ndrag.x, dy = t.clientY - ndrag.y;
    if (!ndrag.on) {
      if (Math.abs(dx) < 10 && Math.abs(dy) < 10) return;
      if (dx > 0 && dx > Math.abs(dy) * 1.4) { ndrag.on = true; document.body.classList.add('ndrag'); } else { ndrag = null; return; }
    }
    e.preventDefault();
    notesFollow(ndrag, t, e.timeStamp, Math.max(0, Math.min(notesWidth(), dx)));
  }, { passive: false });
  const end = () => {
    const d = ndrag; ndrag = null;
    if (d && d.on) notesLetGo(d, !(d.x0 > notesWidth() * 0.33 || (d.v > 0.45 && d.x0 > 30)));
  };
  $(el).addEventListener('touchend', end, { passive: true });
  $(el).addEventListener('touchcancel', end, { passive: true });
}

// On a Mac (another Mac opens this page, or a desktop browser): Esc closes the photo or the notes, or goes back; a
// two-finger swipe to the right on the trackpad goes back too and one to the left opens the notes, except over rows
// that scroll sideways.
document.addEventListener('keydown', e => {
  if (e.key !== 'Escape' || e.isComposing || usagePanel.open) return;
  if (!$('viewer').classList.contains('hidden')) { $('viewer').classList.add('hidden'); return; }
  if (sheetOpen) { sheetShow(false); return; }
  if (notesOpen) { notesShow(false); return; }
  if (current) { if (document.activeElement && document.activeElement.blur) document.activeElement.blur(); back(); }
});
let wheel = 0, wheelTimer = null;
$('chatView').addEventListener('wheel', e => {
  if (!current || Math.abs(e.deltaX) <= Math.abs(e.deltaY) || e.target.closest('.code, .tablewrap, #thumbs, textarea')) return;
  wheel += e.deltaX;
  clearTimeout(wheelTimer);
  wheelTimer = setTimeout(() => { wheel = 0; }, 250);
  if (wheel < -140) { wheel = 0; back(); }
  else if (wheel > 140) { wheel = 0; if (notesChat && !notesOpen) notesShow(true); }
}, { passive: true });

//__PUSH__
document.addEventListener('visibilitychange', () => { if (!document.hidden) { lastList = ''; lastChat = ''; } poll(); });
window.addEventListener('hashchange', route);
route();
</script>
</body>
</html>
"""#
}
