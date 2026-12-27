import Foundation

// Eye of Providence's intent reader (AIEye's EyeIntents) against a fixed table of 120 clean spoken or typed
// requests: Korean, English and mixed, with spacing, polite endings, negation, quotes and several clauses. Written before
// the reader and not changed to fit it. Passing: at least 95% read right and none read as another rule intent (a
// sentence the rules do not know may go to the model, never to the wrong rule). Misheard sentences are W10's table.
let eyeIntentTable: [(String, String)] = [
    // open, many ways
    ("사파리 열어", "open:사파리"), ("사파리 좀 열어 주세요", "open:사파리"), ("사파리를 열어봐", "open:사파리"),
    ("Safari 열어", "open:safari"), ("크롬 띄워", "open:크롬"), ("계산기 켜줘", "open:계산기"), ("계산기 실행해", "open:계산기"), ("텍스트 편집 열어", "open:텍스트 편집"), ("미리보기 열어줘", "open:미리보기"),
    ("메일 열어", "open:메일"), ("메모 앱 열어", "open:메모"), ("캘린더 좀 띄워봐", "open:캘린더"), ("Finder 열어", "open:finder"),
    ("open Safari", "open:safari"), ("Open Chrome.", "open:chrome"), ("launch Calculator", "open:calculator"), ("open Visual Studio Code", "open:visual studio code"),
    ("슬랙 실행시켜줘", "open:슬랙"), ("노션 시작해", "open:노션"), ("카톡 열어줘", "open:카톡"), ("시스템 설정 열어", "open:시스템 설정"),
    // switch, quit, close
    ("크롬으로 가", "switch:크롬"), ("사파리로 전환해", "switch:사파리"), ("switch to Safari", "switch:safari"),
    ("사파리 꺼", "quit:사파리"), ("크롬 종료해", "quit:크롬"), ("quit TextEdit", "quit:textedit"), ("창 닫아", "close"), ("close tab", "close"),
    // addresses and search
    ("apple.com 들어가", "url:https://apple.com"), ("애플 닷컴 들어가 줘", "url:https://apple.com"), ("네이버 닷컴 열어", "url:https://naver.com"),
    ("유튜브 닷컴으로 가", "url:https://youtube.com"), ("go to github.com", "url:https://github.com"), ("https://example.org/docs 열어", "url:https://example.org/docs"),
    ("openai.com 접속해", "url:https://openai.com"), ("날씨 검색해", "search:날씨"), ("오늘 날씨 검색해줘", "search:오늘 날씨"), ("애플 찾아와봐", "search:애플"),
    ("search for cat videos", "search:cat videos"), ("google swift concurrency", "search:swift concurrency"), 
    ("스탠포드 셔틀 시간표 검색", "search:스탠포드 셔틀 시간표"),
    // browser moves
    ("새 탭", "newtab"), ("새 탭 열어", "newtab"), ("new tab", "newtab"), ("뒤로 가", "back"), ("go back", "back"),
    ("앞으로 가", "forward"), ("새로고침", "reload"), ("refresh", "reload"),
    // typing
    ("\"안녕하세요\"라고 써", "type:안녕하세요"), ("안녕하세요라고 입력해", "type:안녕하세요"), ("hello world라고 써줘", "type:hello world"),
    ("type Hello World", "type:Hello World"), ("'사파리 열어'라고 입력해", "type:사파리 열어"), ("“그리고 저녁 먹자”라고 써", "type:그리고 저녁 먹자"),
    ("회의 7시로 바꿔줘라고 써", "type:회의 7시로 바꿔줘"),
    // keys
    ("엔터", "key:return"), ("엔터 쳐", "key:return"), ("enter", "key:return"), ("탭 키 눌러", "key:tab"), ("복사해", "key:cmd+c"), ("붙여넣기", "key:cmd+v"), ("붙여 넣어", "key:cmd+v"), ("paste", "key:cmd+v"), ("잘라내기", "key:cmd+x"), ("실행 취소", "key:cmd+z"), ("되돌려줘", "key:cmd+z"),
    ("undo", "key:cmd+z"), ("전체 선택", "key:cmd+a"), ("select all", "key:cmd+a"), ("저장해", "key:cmd+s"), ("주소창 선택", "key:cmd+l"), ("esc", "key:escape"),
    // scrolling
    ("내려", "scroll:down"), ("아래로 스크롤해", "scroll:down"), ("스크롤 내려줘", "scroll:down"), ("scroll down", "scroll:down"), ("위로 스크롤", "scroll:up"), ("맨 위로", "scroll:top"), ("맨 아래로 가", "scroll:bottom"),
    // named clicks
    ("저장 버튼 눌러", "click:저장"), ("보내기 눌러줘", "click:보내기"), ("확인 클릭해", "click:확인"), ("로그인 버튼을 눌러", "click:로그인"),
    ("Click the Refresh button", "click:refresh"), ("click Send", "click:send"),
    // guidance and questions
    ("보내기 버튼 어디 있어", "locate:보내기"), ("설정 어디야", "locate:설정"), ("저장 버튼 어딨어?", "locate:저장"), ("where is the send button", "locate:send"),
    ("이 페이지 뭐에 대한 거야?", "ask"), ("이거 요약해줘", "ask"), ("지금 몇 시야", "answer:time"), ("what is this page about", "ask"), ("이 메일 읽어줘", "ask"),
    // stop and clear
    ("멈춰", "stop"), ("stop", "stop"), ("취소", "stop"), ("지워", "clear"), ("clear", "clear"),
    // negation
    ("사파리 열지 마", "declined"), ("크롬 띄우지 마", "declined"), ("don't open Safari", "declined"), ("메일 말고 사파리 열어", "open:사파리"),
    ("크롬 말고 사파리로 가", "switch:사파리"),
    // several clauses
    ("사파리 열고 애플 닷컴 들어가 줘", "open:사파리 | url:https://apple.com"), ("크롬 열어서 날씨 검색해", "open:크롬 | search:날씨"),
    ("새 탭 열고 유튜브 닷컴 들어가", "newtab | url:https://youtube.com"), ("텍스트 편집 열고 \"회의록\"이라고 써", "open:텍스트 편집 | type:회의록"),
    ("전체 선택하고 복사해", "key:cmd+a | key:cmd+c"), ("open Safari and go to apple.com", "open:safari | url:https://apple.com"),
    ("계산기 켜고 그리고 메모 열어", "open:계산기 | open:메모"), ("스크롤 내리고 저장 버튼 눌러", "scroll:down | click:저장"),
    ("사파리 열고 그 다음에 새로고침", "open:사파리 | reload"), ("메일 열고 가장 최신 메일 열어", "open:메일 | model"),
    // for the model
    ("가장 최신 메일 열어", "model"), ("이 사진을 바탕화면으로 옮겨", "model"), ("다음 슬라이드로 넘겨", "model"), ("아까 보던 문서 찾아서 열어", "model"),
]

// The apps the table's sentences name (AIEye's EyeApps answers this in the app).
let eyeIntentApps: Set<String> = ["사파리", "safari", "크롬", "chrome", "계산기", "calculator", "텍스트 편집", "미리보기", "메일", "메모", "캘린더",
                                  "finder", "visual studio code", "슬랙", "노션", "카톡", "시스템 설정", "textedit"]

func testEyeIntent() {
    testEyeRouter()
    testEyeRules()
    expect(eyeIntentTable.count == 120, "the table has 120 sentences, has \(eyeIntentTable.count)")
    var right = 0, wrongRule = 0
    let isApp: (String) -> Bool = { eyeIntentApps.contains($0.lowercased()) }
    for (said, want) in eyeIntentTable {
        let got = EyeIntents.parse(said, isApp: isApp).map(\.intent.code).joined(separator: " | ")
        if got == want { right += 1; continue }
        // Wrong in a way that acts: a rule intent other than the one wanted (the model or "declined" would not act wrongly).
        let acts = EyeIntents.parse(said, isApp: isApp).contains { $0.intent.byRule && !["declined", "model"].contains($0.intent.code) && !want.contains($0.intent.code) }
        if acts { wrongRule += 1 }
        print("  eye intent: \(said) → \(got) (want \(want))\(acts ? " WRONG RULE" : "")")
    }
    expect(Double(right) / Double(eyeIntentTable.count) >= 0.95, "intents read right: \(right)/\(eyeIntentTable.count)")
    expect(wrongRule == 0, "no sentence becomes another rule intent: \(wrongRule)")

    // Clauses: quotes are never split, connectors and joined verbs are.
    expect(EyeIntents.split("\"사파리 열고 크롬 열어\"라고 써") == ["\"사파리 열고 크롬 열어\"라고 써"], "quoted text stays one clause")
    expect(EyeIntents.split("사파리 열고 크롬 열어") == ["사파리 열어", "크롬 열어"], "a joined verb ends a clause in its plain form")
    expect(EyeIntents.parse("가장 최신 메일 열어", isApp: isApp).map(\.intent.code) == ["model"], "opening what is not an app is for the model")
    expect(EyeIntents.parse("메일 열고 최신 메일 찾아서 답장 눌러", isApp: isApp).map(\.intent.code) == ["open:메일", "model"],
           "from the first clause the rules do not know, the model gets the rest")
    // A negation ends at its sentence and stays in the model's goal as a limit (the bench's browser-10 lost both).
    let limited = "현재 연습 페이지 안에서만 작업해. 다른 앱은 열지 마. 다크 모드를 켜고 음량을 30으로 맞춘 다음 저장해."
    let limitedGoal = EyeIntents.parse(limited, isApp: isApp).compactMap { if case .model(let g) = $0.intent { return g }; return nil }
    expect(limitedGoal.count == 1 && ["연습 페이지 안에서만", "열지 마", "다크 모드를 켜", "음량을 30"].allSatisfy(limitedGoal[0].contains),
           "a negated sentence keeps its neighbors and stays in the goal: \(limitedGoal)")
    let later = EyeIntents.parse("다른 앱은 열지 마. 최신 메일 찾아서 답장 눌러", isApp: isApp)
    expect(later.map(\.intent.code) == ["model"] && later.first?.intent == .model("다른 앱은 열지 마. 최신 메일 찾아서 답장 눌러"),
           "a negation before the model's clause is part of its goal: \(later)")
    let codes = { (said: String) in EyeIntents.parse(said, isApp: isApp).map(\.intent.code) }
    expect(codes("다른 앱은 열지 마. 다운로드 폴더 열어") == ["model"], "a rule after a limit goes to the model, which can keep it")
    expect(codes("Don't open Safari. Find the latest email") == ["model"], "an apostrophe does not hide the next sentence")
    expect(codes("사파리 열지 마. 크롬 열지 마.") == ["declined"], "only negations: still declined, nothing done")
    expect(codes("type Hello. Close tab").count == 1, "a sentence inside text to type is never a command")
    expect(EyeIntents.compact("사파리 좀 열어 주세요.") == "사파리열어", "spacing and polite endings")
    expect(EyeIntents.clickLabel("Click the Refresh button") == "refresh" && EyeIntents.clickLabel("검색 버튼 눌러") == "검색"
           && EyeIntents.clickLabel("로그인 버튼을 눌러줘") == "로그인" && EyeIntents.clickLabel("사파리 열어") == nil, "click labels")

    // Search words lose the spoken command after them ("검색 좀 해봐", "검색을 해줘", "검색하기") and a "좀"/"한 번" just
    // before it, spaced or glued; a query that names 검색 itself keeps it (only the last 검색 is the command), and so do
    // words inside a quoted query.
    let searches: [(String, String)] = [
        ("Safari 켜서 오늘 뉴스 검색 좀 해봐", "open:safari | search:오늘 뉴스"), ("날씨 검색을 해줘", "search:날씨"),
        ("오늘 뉴스 좀 검색해 주세요", "search:오늘 뉴스"), ("고양이 영상 검색하기", "search:고양이 영상"),
        ("맛집 검색 한번 해봐", "search:맛집"), ("서울 날씨 검색 해 줘", "search:서울 날씨"),
        ("검색 기록 지우는 법 검색해줘", "search:검색 기록 지우는 법"), ("구글 검색 순위 검색 좀 해 줘", "search:구글 검색 순위"),
        ("오늘 뉴스좀 검색해줘", "search:오늘 뉴스"), ("오늘 뉴스 한 번 검색해줘", "search:오늘 뉴스"), ("날씨를 좀 검색해", "search:날씨"),
        ("\"나 좀 봐\" 검색해줘", "search:나 좀 봐"),
    ]
    for (said, want) in searches {
        let got = EyeIntents.parse(said, isApp: isApp).map(\.intent.code).joined(separator: " | ")
        expect(got == want, "search tail: \(said) → \(got) (want \(want))")
    }
    testEyeEveryday()
    testEyeImpliedApps()
    testEyeScreenScoring()
}

// M9 (docs/EYE_SKYFALL_PLAN.md): 40 everyday requests, Korean and English, each marked with where it should end: "rule"
// (EyeIntents alone, no model), "local" (this Mac's model, F8) or "cloud". Kamil Skyfall's bench/everyday 11 (04da3e6,
// bench/everyday/cases.json; its still-page case is the second "scroll down") are here as said and in Korean. A rule
// sentence must read as `want` now; one the rules cannot read yet is "rule-later" (F1 keymap, F3 switches and answers,
// F4 compound opens) and passes, printed, so the rule that learns it moves it to "rule". A local or cloud sentence reads
// as `want` and must reach the model (its last clause is not a rule's). `app`: the app it implies (F2, EyeApps.implied).
let eyeEverydayTable: [(said: String, lane: String, want: String, app: String?)] = [
    // Kamil's everyday 11, as said
    ("press 7", "rule", "click:7", nil), ("scroll down", "rule", "scroll:down", nil), ("scroll down", "rule", "scroll:down", nil),
    ("open calculator and add 2 and 2", "local", "open:calculator | model", nil), ("open safari and mail", "rule", "open:safari | open:mail", "com.apple.Safari"),
    ("switch to safari", "rule", "switch:safari", nil), ("reload", "rule", "reload", nil), ("next tab", "rule", "key:cmd+shift+]", nil),
    ("zoom in", "rule", "key:cmd+=", nil), ("type hello world", "rule", "type:hello world", nil), ("open downloads", "rule", "open:finder | key:cmd+option+l", "com.apple.finder"),
    // the same 11 in Korean (reload: TextEdit in front, which has no reload; the second scroll: a page that does not move)
    ("7 눌러", "rule", "click:7", nil), ("아래로 스크롤해", "rule", "scroll:down", nil), ("스크롤 내려", "rule", "scroll:down", nil),
    ("계산기 열고 2 더하기 2 해줘", "local", "open:계산기 | model", nil), ("사파리랑 메일 열어", "rule", "open:사파리 | open:메일", "com.apple.Safari"),
    ("사파리로 전환해", "rule", "switch:사파리", nil), ("새로고침", "rule", "reload", nil), ("다음 탭", "rule", "key:cmd+shift+]", nil),
    ("확대해", "rule", "key:cmd+=", nil), ("hello world라고 입력해", "rule", "type:hello world", nil), ("다운로드 폴더 열어", "rule", "open:finder | key:cmd+option+l", "com.apple.finder"),
    // apps a request implies
    ("미리 알림에 우유 추가", "local", "model", "com.apple.reminders"), ("remind me to buy milk", "local", "model", "com.apple.reminders"),
    ("캘린더에 내일 3시 회의 잡아줘", "cloud", "model", "com.apple.iCal"), ("find the latest email about the staging server", "cloud", "model", "com.apple.mail"),
    ("엄마한테 문자 보내줘", "cloud", "model", "com.apple.MobileSMS"), ("노래 틀어줘", "local", "model", "com.apple.Music"),
    ("이 메일에 답장해줘", "cloud", "model", "com.apple.mail"), ("유튜브에서 고양이 영상 찾아줘", "rule", "search:고양이 영상@youtube", "com.apple.Safari"),
    // switches and quick answers (F3)
    ("와이파이 꺼", "rule", "switch:wifi:off", nil), ("볼륨 낮춰", "rule", "key:volume-down", nil),
    ("17 곱하기 3은?", "rule", "answer:51", nil), ("what time is it", "rule", "answer:time", nil),
    // what the rules already do
    ("사파리 열고 apple.com 들어가", "rule", "open:사파리 | url:https://apple.com", nil), ("전체 선택하고 복사해", "rule", "key:cmd+a | key:cmd+c", nil),
    ("맨 위로", "rule", "scroll:top", nil), ("open Notes", "rule", "open:notes", "com.apple.Notes"),
    // the screen decides
    ("저장 버튼 어디 있어", "local", "locate:저장", nil), ("이 페이지 요약해줘", "cloud", "ask", nil),
]

// The Mac's apps for the everyday table: bundle IDs, so EyeApps' Korean and English aliases apply.
let eyeEverydayApps = [("com.apple.Safari", "Safari"), ("com.google.Chrome", "Google Chrome"), ("com.apple.calculator", "Calculator"),
                       ("com.apple.mail", "Mail"), ("com.apple.Notes", "Notes"), ("com.apple.reminders", "Reminders"), ("com.apple.iCal", "Calendar"),
                       ("com.apple.finder", "Finder"), ("com.apple.TextEdit", "TextEdit"), ("com.apple.MobileSMS", "Messages"), ("com.apple.Music", "Music"),
                       ("com.apple.systempreferences", "System Settings")].map { EyeAppInfo(bundleID: $0.0, name: $0.1, names: [$0.1]) }

func testEyeEveryday() {
    let table = eyeEverydayTable
    expect(table.count == 40, "the everyday table has 40 sentences, has \(table.count)")
    expect(table.allSatisfy { ["rule", "rule-later", "local", "cloud"].contains($0.lane) }, "every sentence has a lane")
    let korean = table.filter { $0.said.unicodeScalars.contains { $0.value >= 0xAC00 && $0.value <= 0xD7A3 } }.count
    expect(korean >= 15 && table.count - korean >= 15, "Korean and English both: \(korean) Korean")
    let isApp: (String) -> Bool = { if case .none = EyeApps.match($0, in: eyeEverydayApps) { return false }; return true }
    var later: [String] = []
    for row in table {
        let intents = EyeIntents.parse(row.said, isApp: isApp).map(\.intent)
        let got = intents.map(\.code).joined(separator: " | ")
        switch row.lane {
        case "rule": expect(got == row.want, "everyday rule: \(row.said) → \(got) (want \(row.want))")
        case "rule-later": later.append("\(row.said) → \(got)\(got == row.want ? " (now read: mark it rule)" : "")")
        default:
            expect(got == row.want, "everyday \(row.lane): \(row.said) → \(got) (want \(row.want))")
            expect(intents.last.map { !$0.byRule } == true, "everyday \(row.lane): the rules alone never finish \(row.said)")
        }
        if let app = row.app {
            let implied = EyeApps.implied(row.said, in: eyeEverydayApps)?.bundleID
            expect(implied == app, "everyday implied app: \(row.said) → \(implied ?? "none") (want \(app))")
        }
    }
    let fast = table.filter { $0.lane != "cloud" }.count
    print("  eye everyday: \(table.filter { $0.lane == "rule" }.count) rule now, \(later.count) rule later, \(table.filter { $0.lane == "local" }.count) local, \(table.count - fast) cloud; fast path \(fast)/\(table.count)")
    for line in later { print("    later: " + line) }
}

// F2: the app a request implies without naming it to open; a word counts only whole, and only in a request that acts.
func testEyeImpliedApps() {
    let apps = eyeEverydayApps
    let cases: [(String, String?)] = [
        ("메모에 장보기 목록 적어줘", "com.apple.Notes"), ("오늘 할 일에 보고서 추가해", "com.apple.reminders"), ("add milk to reminders", "com.apple.reminders"),
        ("play some music", "com.apple.Music"), ("search the web for pizza", "com.apple.Safari"), ("크롬에서 날씨 찾아", "com.google.Chrome"),
        ("내 메일", nil), ("노트북 사진 찾아", nil), ("문자열 복사해", nil), ("my email", nil), ("일정하게 정리해", nil),
    ]
    for (said, want) in cases {
        let got = EyeApps.implied(said, in: apps)?.bundleID
        expect(got == want, "implied app: \(said) → \(got ?? "none") (want \(want ?? "none"))")
    }
    expect(EyeApps.implied("search the web for pizza", in: apps, browser: "com.google.Chrome")?.bundleID == "com.google.Chrome",
           "the web means the default browser")
    expect(EyeApps.implied("크롬에서 날씨 찾아", in: apps.filter { $0.bundleID != "com.google.Chrome" }) == nil, "an app that is not here is not implied")
    // System apps' Korean names come from InfoPlist.loctable (read-only, the OS's own bundle).
    let chess = URL(fileURLWithPath: "/System/Applications/Chess.app")
    if FileManager.default.fileExists(atPath: chess.path) {
        let names = EyeApps.readBundle(at: chess, ownBundle: nil)?.names ?? []
        expect(names.contains("체스") && names.contains("Chess"), "a system app's Korean name from its loctable: \(names)")
    }
}

// F6: the local multiple choice the fast path asks (F8) is the server's screen.session.score now (ScreenScoring and
// LocalScreenSession read the engine's /eye/score inside AI Illuminati's ModelHub): an engine without it answers
// `unsupported`, so the Eye takes the next lane; other failures keep the server's words; the scores come in the order asked.
func testEyeScreenScoring() {
    MainActor.assumeIsolated {
        let hub = EyeTestHub()
        defer { hub.stop() }
        let brain = RemoteScreenBrain(client: hub.client)
        expect(eyeStartBrain(brain) == nil && brain.isOn, "the screen session starts")
        defer { brain.stop() }
        let asked = ["A", "B", "none"]
        func scored(_ reply: Result<[String: Any], ModelHubClientError>) -> Result<ScreenScores, ScreenFailure> {
            hub.score = reply
            return brain.score(asked, question: "Which opens Settings?")
        }
        func scores(_ logProbs: [Double], prefill: Int = 0, total: Int = 0) -> [String: Any] {
            ["scores": zip(asked, logProbs).map { ["candidate": $0.0, "logProb": $0.1] }, "shares": [], "prefillMS": prefill, "totalMS": total]
        }
        if case .failure(let f) = scored(.failure(ModelHubClientError(ModelHubErrorCode.unsupported, "not found"))) { expect(f.unsupported, "404 is unsupported") }
        else { expect(false, "404 fails") }
        if case .failure(let f) = scored(.failure(ModelHubClientError(ModelHubErrorCode.failed, "The Eye server did not answer."))) {
            expect(!f.unsupported && f.message == "The Eye server did not answer.", "other failures keep the engine's words")
        } else { expect(false, "a failure stays a failure") }
        if case .failure(let f) = scored(.success(["tokens": 42])) { expect(!f.unsupported, "a reply the Eye cannot read is an error, not unsupported") }
        else { expect(false, "an unreadable reply fails") }
        if case .success(let s) = scored(.success(scores([-0.1, -2.5, -4], prefill: 12, total: 30))) {
            expect(s.scores.map(\.candidate) == asked && s.scores[0].logProb == -0.1 && s.prefillMS == 12 && s.totalMS == 30 && s.best?.candidate == "A",
                   "scores in the order asked: \(s)")
        } else { expect(false, "scores read") }
        let sent = hub.sessions.last { $0.op == "screen.session.score" }?.params ?? [:]
        hub.score = .success(scores([-0.1, -2.5, -4]))
        _ = hub.client.screenSessionScore(sessionId: sent["sessionId"] as? String ?? "", candidates: asked, question: "Which opens Settings?", fromCheckpoint: "clean")
        let withCheckpoint = hub.sessions.last { $0.op == "screen.session.score" }?.params ?? [:]
        expect(sent["candidates"] as? [String] == asked && sent["question"] as? String == "Which opens Settings?"
               && (sent["sessionId"] as? String)?.hasPrefix("eye-") == true && withCheckpoint["fromCheckpoint"] as? String == "clean",
               "the request names the question, candidates and checkpoint")
        hub.score = .success(["scores": [["candidate": "yes", "logProb": -0.01], ["candidate": "no", "logProb": -5]], "shares": [], "prefillMS": 0, "totalMS": 0])
        if case .success(let yn) = brain.score(["yes", "no"], question: "done?") {
            expect(yn.best?.candidate == "yes" && (yn.best?.share ?? 0) > 0.95, "yes share")
        } else { expect(false, "yes share") }
    }
}

// MacControl's results name chat AIs' tools; what EyeHands.perform hands Eye's panel and model leaves those out.
func testEyeToolText() {
    let cases: [(String, String)] = [
        ("Open app · Safari. The screen changed: take mac_screenshot again.", "Open app · Safari."),
        ("앱 열기 · Safari. 화면이 바뀌었으니 mac_screenshot을 다시 찍으세요.", "앱 열기 · Safari."),
        ("The point is outside the newest screenshot. Take mac_screenshot again and use its pixels.", "The point is outside the newest screenshot."),
        ("Safari · front window\nNo elements: this app shares almost nothing through Accessibility. Use mac_screenshot (ocr: true for its text only).",
         "Safari · front window\nNo elements: this app shares almost nothing through Accessibility."),
        ("요소가 없어요: 이 앱은 손쉬운 사용 정보를 거의 주지 않아요. mac_screenshot(ocr: true면 글자만)을 쓰세요.", "요소가 없어요: 이 앱은 손쉬운 사용 정보를 거의 주지 않아요."),
        ("'Foo' 앱을 찾지 못했어요. mac_windows로 이름을 확인하세요.", "'Foo' 앱을 찾지 못했어요."),
        ("#4 is not a text field. Use mac_click.", "#4 is not a text field."),
        ("Open address https://apple.com · Safari", "Open address https://apple.com · Safari"),
        ("Open app · mac_helper. The screen changed: take mac_screenshot again.", "Open app · mac_helper."),
    ]
    for (chat, eye) in cases {
        let got = EyeToolText.forEye(chat)
        expect(got == eye, "Eye text: \(chat) → \(got)")
    }
    for chat in ["#3 is not in the newest mac_ui list. Look again with mac_ui.", "#3 요소가 최근 mac_ui 목록에 없어요. mac_ui로 다시 보세요.",
                 "element is a #number from mac_ui (a positive whole number).", "element(mac_ui의 #번호)나 x, y를 주세요.",
                 "Safari · no change since the last mac_ui", "Look again with mac_ui."] {
        let got = EyeToolText.forEye(chat)
        expect(!got.isEmpty && !got.contains("mac_"), "no tool name for Eye: \(chat) → \(got)")
    }
    expect(EyeToolText.forEye("#3 is not in the newest mac_ui list. Look again with mac_ui.").contains("#3"), "the element number stays")
}
