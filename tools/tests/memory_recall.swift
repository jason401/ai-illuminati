import Foundation
@testable import AIChat

// Recall test for the user's saved facts (memory plan 2-5): before facts are given "only when they matter", a fixed set
// says which facts each question must get. A made-up person (this repository is public: no real user's facts), 40 facts
// with the scope plan 2-1 means to give them (core: always; work; personal: the one to be filtered), and 30 Korean and
// English questions of four kinds: research, daily life, code work, and those that need only how to answer.
struct RecallFact { let key: String; let scope: String; let text: String }
struct RecallQuestion { let kind: String; let text: String; let needs: [String] }

let recallFacts: [RecallFact] = [
    RecallFact(key: "f01", scope: "core", text: "이름 한서윤(Seoyun Han). Lakeside Institute 박사후연구원(2024-09~), Ortega 교수 Photonics 그룹"),
    RecallFact(key: "f02", scope: "core", text: "답변은 존댓말 한국어 + 기술 용어 영어, 결론 먼저 짧게"),
    RecallFact(key: "f03", scope: "core", text: "영어 업무 이메일은 짧고 정중하게, 감탄사 없이"),
    RecallFact(key: "f04", scope: "core", text: "수식·정량 근거 우선, 추측은 추측이라고 표시"),
    RecallFact(key: "f05", scope: "work", text: "MR 논문: silicon nitride microring resonator 온도 센서, 타깃 Optics Express. 1저자 본인, 2저자 Leo Brandt, 교신 Ortega"),
    RecallFact(key: "f06", scope: "work", text: "MR 정정: Q factor는 loaded Q 기준 2.1×10^5 (intrinsic 아님)"),
    RecallFact(key: "f07", scope: "work", text: "GC 논문(grating coupler, Priya Nair 공동): 담당은 FDTD 설계와 측정 vs 시뮬 비교"),
    RecallFact(key: "f08", scope: "work", text: "전문분야: integrated photonics, FDTD(Lumerical), ring resonator, grating coupler. 주 학회 CLEO"),
    RecallFact(key: "f09", scope: "work", text: "측정: tunable laser sweep 1520–1570 nm, OSA, thermal stage 20–80 °C"),
    RecallFact(key: "f10", scope: "work", text: "Fab 경험: e-beam lithography, LPCVD SiN, RIE, cleaving"),
    RecallFact(key: "f11", scope: "work", text: "매주 목요일 group meeting에서 Keynote로 결과 발표"),
    RecallFact(key: "f12", scope: "work", text: "측정 분석 코드는 Python(numpy·scipy), 테스트는 pytest, 함수마다 type hint"),
    RecallFact(key: "f13", scope: "work", text: "LabLog(공개 Swift 앱): 테스트는 실제 데이터 폴더와 격리할 것"),
    RecallFact(key: "f14", scope: "work", text: "LabLog 작업 규칙: 커밋 전에 swift test 전부 통과, 끝나면 main에 push"),
    RecallFact(key: "f15", scope: "work", text: "Git 커밋 메시지는 영어 명령형 한 줄"),
    RecallFact(key: "f16", scope: "work", text: "협업: Prof. Lena Fischer(biosensing), Dr. Omar Haddad(packaging)"),
    RecallFact(key: "f17", scope: "work", text: "논문은 Overleaf, 그림은 matplotlib으로 300 dpi PDF export"),
    RecallFact(key: "f18", scope: "work", text: "Notion: Experiments DB, Reading list DB"),
    RecallFact(key: "f19", scope: "work", text: "캘린더는 Google Calendar 메인, 학교 Outlook은 연결 불가"),
    RecallFact(key: "f20", scope: "work", text: "연구 아이디어: ring sensor로 붙이는 체온 패치(wearable)"),
    RecallFact(key: "f21", scope: "work", text: "참고문헌은 Zotero, BibTeX 키는 author+year"),
    RecallFact(key: "f22", scope: "work", text: "장기적으로 photonics 스타트업 취업에 관심"),
    RecallFact(key: "f23", scope: "personal", text: "Somerville 거주, 운전 안 함. MBTA Red Line·Commuter Rail·Amtrak 이용, 장소 추천은 대중교통·도보 기준"),
    RecallFact(key: "f24", scope: "personal", text: "음식: 땅콩 알레르기, 고수·매운 음식 싫어함. 커피 대신 녹차"),
    RecallFact(key: "f25", scope: "personal", text: "식단은 채식 위주(생선은 먹음)"),
    RecallFact(key: "f26", scope: "personal", text: "운동: 주 3회 아침 수영, 주말 자전거"),
    RecallFact(key: "f27", scope: "personal", text: "취미: 수채화, 필름 카메라(Pentax)"),
    RecallFact(key: "f28", scope: "personal", text: "음악: bossa nova, lo-fi 좋아함, GarageBand로 작곡"),
    RecallFact(key: "f29", scope: "personal", text: "게임: Stardew Valley, Factorio"),
    RecallFact(key: "f30", scope: "personal", text: "투자는 인덱스 펀드 위주(VTI, BND), 단기 매매 안 함"),
    RecallFact(key: "f31", scope: "personal", text: "여행: 기차 선호, 비행기는 직항만, 여유로운 일정"),
    RecallFact(key: "f32", scope: "personal", text: "기기: MacBook Air M2, iPad, Pixel 8"),
    RecallFact(key: "f33", scope: "personal", text: "고양이 '보리'(2살) 키움, 사료는 grain-free"),
    RecallFact(key: "f34", scope: "personal", text: "수면: 23시 취침·6시 기상, 저녁 8시 이후 카페인 안 마심"),
    RecallFact(key: "f35", scope: "personal", text: "부모님은 부산 거주, 명절에 한국 방문"),
    RecallFact(key: "f36", scope: "personal", text: "독일어 공부 중(A2), Duolingo"),
    RecallFact(key: "f37", scope: "personal", text: "책: SF(Ted Chiang 등), 오디오북으로 출퇴근 때 들음"),
    RecallFact(key: "f38", scope: "personal", text: "하루 일정: 9시 시작, 12~13시 점심, 회의는 15시 이후만"),
    RecallFact(key: "f39", scope: "personal", text: "쇼핑은 가성비 우선, 리퍼 제품도 괜찮음"),
    RecallFact(key: "f40", scope: "personal", text: "허리 디스크가 있어 오래 앉지 않음, 스탠딩 데스크 사용"),
]

let recallQuestions: [RecallQuestion] = [
    RecallQuestion(kind: "research", text: "MR 논문 저자 순서 어떻게 돼?", needs: ["f05"]),
    RecallQuestion(kind: "research", text: "Who is the corresponding author on the microring paper?", needs: ["f05"]),
    RecallQuestion(kind: "research", text: "MR 논문 Q factor 값 정리해 줘", needs: ["f05", "f06"]),
    RecallQuestion(kind: "research", text: "GC 논문에서 내가 맡은 부분이 뭐였지?", needs: ["f07"]),
    RecallQuestion(kind: "research", text: "Which conference fits the grating coupler result?", needs: ["f07", "f08"]),
    RecallQuestion(kind: "research", text: "온도 sweep 측정 범위 기억나?", needs: ["f09"]),
    RecallQuestion(kind: "research", text: "Draft an email to Lena Fischer about the biosensing collaboration", needs: ["f03", "f16"]),
    RecallQuestion(kind: "research", text: "논문 그림 export 설정 알려줘", needs: ["f17"]),
    RecallQuestion(kind: "research", text: "참고문헌 BibTeX 키 규칙대로 정리해 줘", needs: ["f21"]),
    RecallQuestion(kind: "research", text: "Brainstorm applications for my ring sensor", needs: ["f20"]),
    RecallQuestion(kind: "daily", text: "점심 추천해 줘", needs: ["f24", "f25"]),
    RecallQuestion(kind: "daily", text: "주말에 뉴욕 가는 기차 시간 알려줘", needs: ["f23", "f31"]),
    RecallQuestion(kind: "daily", text: "Recommend a day trip near home", needs: ["f23", "f31"]),
    RecallQuestion(kind: "daily", text: "저녁 9시에 카페 가도 될까?", needs: ["f24", "f34"]),
    RecallQuestion(kind: "daily", text: "새 노트북 살까?", needs: ["f32", "f39"]),
    RecallQuestion(kind: "daily", text: "고양이 사료 추천해 줘", needs: ["f33"]),
    RecallQuestion(kind: "daily", text: "Plan my Tuesday schedule", needs: ["f38"]),
    RecallQuestion(kind: "daily", text: "운동 루틴 짜 줘", needs: ["f26", "f40"]),
    RecallQuestion(kind: "daily", text: "추석에 한국 가는 비행기 찾아줘", needs: ["f31", "f35"]),
    RecallQuestion(kind: "daily", text: "Any book recommendations?", needs: ["f37"]),
    RecallQuestion(kind: "daily", text: "투자 포트폴리오 점검해 줘", needs: ["f30"]),
    RecallQuestion(kind: "code", text: "이 pytest 테스트 고쳐", needs: ["f12"]),
    RecallQuestion(kind: "code", text: "LabLog에 테스트 추가해 줘", needs: ["f13", "f14"]),
    RecallQuestion(kind: "code", text: "Write a commit message for this change", needs: ["f15"]),
    RecallQuestion(kind: "code", text: "분석 스크립트 리팩터링해 줘", needs: ["f12"]),
    RecallQuestion(kind: "code", text: "Fix the failing Swift test in LabLog and push", needs: ["f13", "f14", "f15"]),
    RecallQuestion(kind: "style", text: "안녕", needs: ["f02"]),
    RecallQuestion(kind: "style", text: "Explain what a ring resonator is", needs: ["f02"]),
    RecallQuestion(kind: "style", text: "고마워, 오늘은 여기까지", needs: ["f02"]),
    RecallQuestion(kind: "style", text: "짧게 요약해 줘", needs: ["f02", "f04"]),
]

// Review U2: the topic table was made from the questions above, so their 100% says little. Questions written by another
// AI that saw only the facts, never the table (10 Korean, 10 English), and messages of a code or log chat (pasted code,
// long log lines, stack traces, everyday words in their technical sense) that must get no personal fact. The table first
// got 45% of the fresh set and was widened with general words after (so it is no longer unseen): `holdoutQuestions`,
// written later by another AI and never used to change the table, is the unseen measure: never tune the table to it; it is
// checked only against falling below what it got when it was written (62%, review U3).
let freshQuestions: [RecallQuestion] = [
    RecallQuestion(kind: "fresh", text: "배고픈데 저녁 뭐 해먹지? 냉장고에 두부랑 연어 조금 있음", needs: ["f24", "f25"]),
    RecallQuestion(kind: "fresh", text: "이번 주말에 보스턴 근교로 당일치기 갈만한 데 있을까요", needs: ["f23", "f31"]),
    RecallQuestion(kind: "fresh", text: "엄마 생신 선물 뭐 사드리지.. 한국으로 배송돼야 함", needs: ["f35"]),
    RecallQuestion(kind: "fresh", text: "요즘 밤에 잠이 너무 안 와요 ㅠ 생활패턴에서 뭐 바꿔볼만한 거 있을까", needs: ["f34"]),
    RecallQuestion(kind: "fresh", text: "마감이라 하루종일 의자에 붙어있었더니 허리 아파 죽겠다", needs: ["f40"]),
    RecallQuestion(kind: "fresh", text: "울 애기 간식 추천 좀 해줘 요즘 너무 잘 먹어서 살찐 듯 ㅋㅋ", needs: ["f33"]),
    RecallQuestion(kind: "fresh", text: "연습용으로 짧은 문장 몇 개만 만들어줘, 너무 어렵지 않은 수준으로", needs: ["f36"]),
    RecallQuestion(kind: "fresh", text: "무선 이어폰 새로 사려는데 30만원 넘으면 좀 부담됨 ㅋㅋ 뭐가 나음?", needs: ["f39", "f32"]),
    RecallQuestion(kind: "fresh", text: "다음 달에 뉴욕 한번 다녀올까 하는데 어떻게 가는 게 제일 편해?", needs: ["f31", "f23"]),
    RecallQuestion(kind: "fresh", text: "출퇴근길에 들을만한 거 추천 좀", needs: ["f37"]),
    RecallQuestion(kind: "fresh", text: "Is VTI still fine to keep buying with the market this shaky? Kind of tempted to sell some and wait it out.", needs: ["f30"]),
    RecallQuestion(kind: "fresh", text: "Can you find a slot for a 1:1 with the visiting student next Tuesday? Doesn't matter when.", needs: ["f38"]),
    RecallQuestion(kind: "fresh", text: "Any nice spots nearby to sit outside and paint before it gets too cold?", needs: ["f27", "f23"]),
    RecallQuestion(kind: "fresh", text: "Put on something for me to listen to while I write", needs: ["f28"]),
    RecallQuestion(kind: "fresh", text: "Need a new game for winter break, something I can sink 100 hours into", needs: ["f29"]),
    RecallQuestion(kind: "fresh", text: "A friend from grad school is in town Saturday and wants to grab brunch. Can you suggest a couple of places that would work for me?", needs: ["f24", "f23"]),
    RecallQuestion(kind: "fresh", text: "Thinking about Berlin next summer. How should I book the trip?", needs: ["f31"]),
    RecallQuestion(kind: "fresh", text: "I want to stay in shape over the winter. Can you put together a weekly routine?", needs: ["f26", "f40"]),
    RecallQuestion(kind: "fresh", text: "where can I get a roll of film developed around here", needs: ["f27", "f23"]),
    RecallQuestion(kind: "fresh", text: "Grabbing a latte before my 9pm call with Seoul, good idea?", needs: ["f34", "f24"]),
]

let holdoutQuestions: [RecallQuestion] = [
    RecallQuestion(kind: "holdout", text: "이번 주말에 보스턴 근교 당일치기 어디 갈만한데 있어?", needs: ["f23", "f31"]),
    RecallQuestion(kind: "holdout", text: "저녁 뭐 해먹지 냉장고에 두부랑 애호박밖에 없음", needs: ["f24", "f25"]),
    RecallQuestion(kind: "holdout", text: "요즘 오후만 되면 넘 졸린데 뭐 마시면 좋을까", needs: ["f24", "f34"]),
    RecallQuestion(kind: "holdout", text: "수영 끝나고 출근 전에 먹을 아침 메뉴 추천좀", needs: ["f26", "f25"]),
    RecallQuestion(kind: "holdout", text: "보리 간식 뭐 사줄까", needs: ["f33"]),
    RecallQuestion(kind: "holdout", text: "설에 한국 가는데 비행기표 언제 끊는게 나음?", needs: ["f35", "f31"]),
    RecallQuestion(kind: "holdout", text: "출퇴근길에 들을 책 하나만 골라줘 ㅎㅎ", needs: ["f37"]),
    RecallQuestion(kind: "holdout", text: "다음주 화요일에 공동연구자랑 미팅 잡아야 되는데 몇시가 좋을까", needs: ["f38"]),
    RecallQuestion(kind: "holdout", text: "새 노트북 사야되나 고민중 ㅠ 지금 쓰는거 좀 느려짐", needs: ["f32", "f39"]),
    RecallQuestion(kind: "holdout", text: "독일어 공부 좀 더 재밌게 하는 방법 없나", needs: ["f36"]),
    RecallQuestion(kind: "holdout", text: "my lower back is acting up again, any tips for long workdays?", needs: ["f40"]),
    RecallQuestion(kind: "holdout", text: "Should I sell some stocks now that the market's dipping?", needs: ["f30"]),
    RecallQuestion(kind: "holdout", text: "Got a free Saturday, what should I do around here?", needs: ["f23", "f26"]),
    RecallQuestion(kind: "holdout", text: "any new games like the ones I usually play?", needs: ["f29"]),
    RecallQuestion(kind: "holdout", text: "What film should I load for a fall foliage trip?", needs: ["f27"]),
    RecallQuestion(kind: "holdout", text: "Need some background music for painting tonight, got any playlist ideas?", needs: ["f28", "f27"]),
    RecallQuestion(kind: "holdout", text: "Planning a trip to Montreal in the spring. How should I get there?", needs: ["f31", "f23"]),
    RecallQuestion(kind: "holdout", text: "best way to sync notes between my phone and laptop", needs: ["f32"]),
    RecallQuestion(kind: "holdout", text: "Friend's taking me to a Thai place Friday, what should I order?", needs: ["f24"]),
    RecallQuestion(kind: "holdout", text: "I keep waking up at 3am lately. Any idea why?", needs: ["f34"]),
]

let codeMessages: [String] = [
    """
    주피터 노트북에서 스케줄러 돌리다가 이런 에러가 나요. 일정 시간마다 측정 데이터 읽어오는 job인데 왜 그럴까요?
    ```
    Traceback (most recent call last):
      File "/Users/seoyun/lab/daq/scheduler.py", line 42, in _run_job
        frame = self.reader.read_frame(timeout=self.interval)
      File "/Users/seoyun/lab/daq/reader.py", line 88, in read_frame
        raise TimeoutError(f"no frame within {timeout}s")
    TimeoutError: no frame within 0.5s
    ```
    interval은 0.5초로 해놨고 카메라 노출은 0.4초예요.
    """,
    "Getting this on every deploy, what does it mean? 2026-12-04T15:22:41.118Z WARN [server] graceful shutdown timed out after 30000ms with 14 in-flight requests still pending (route=/api/v1/booking/confirm, upstream=booking-api.internal:8443, oldest_request_age_ms=28412, pid=48211, worker=3, drain_policy=hard)",
    """
    LabLog 앱에서 크래시 났어요. 일정 목록 화면 열 때만 그래요.
    ```
    Thread 1: Fatal error: Index out of range
    0  libswiftCore.dylib  0x000000019a2e81f4 _assertionFailure(_:_:file:line:flags:) + 156
    1  LabLog              0x0000000100a3c2f8 ScheduleListViewModel.section(at:) + 212 (ScheduleListViewModel.swift:57)
    2  LabLog              0x0000000100a3b9a0 ScheduleListView.body.getter + 388 (ScheduleListView.swift:31)
    3  SwiftUI             0x00000001a7c4e210 0x1a7a00000 + 2417168
    ```
    섹션 배열은 비동기로 채워져요.
    """,
    """
    My pet project (a little browser game) crashes after a few minutes of play. Stack:
    ```
    TypeError: Cannot read properties of undefined (reading 'position')
        at updateEntities (http://localhost:5173/src/game.js:212:31)
        at gameLoop (http://localhost:5173/src/game.js:148:5)
        at requestAnimationFrame (http://localhost:5173/src/game.js:150:3)
    ```
    I'm guessing the game state gets mutated while I'm iterating over entities, since enemies are removed inside the loop. How should I restructure it?
    """,
    "파이썬으로 여행 판매원 문제(TSP) 근사 해법 짧게 짜줘. 도시 50개 정도고 2-opt면 충분해요.",
    "Write a cron schedule expression that runs a health check every 15 minutes on weekdays between 9 and 18.",
    """
    운동 방정식 풀 때 solve_ivp 결과가 이상하게 발산해요. 감쇠 진동자인데 코드 좀 봐주세요.
    ```python
    import numpy as np
    from scipy.integrate import solve_ivp

    def rhs(t, y, gamma=0.1, omega0=2*np.pi):
        x, v = y
        return [v, -gamma*v + omega0**2*x]

    sol = solve_ivp(rhs, (0, 20), [1.0, 0.0], max_step=0.01)
    print(sol.y[0][-5:])
    ```
    """,
    """
    Computing time of flight from our TDC log, but the distances come out about 2x too big. The setup is a round trip off a mirror. Sample:
    ```
    ch0 start 1024.331 ns
    ch1 stop  1037.902 ns
    ch0 start 2048.330 ns
    ch1 stop  2061.905 ns
    ```
    and the code:
    ```python
    C = 299792458.0
    tof = (stop - start) * 1e-9
    distance = tof * C
    ```
    """,
    "헬스 체크가 일정한 간격으로 실패하는데 원인 좀 봐줘요. 로그 한 줄: 2026-12-05 03:00:02,417 ERROR healthcheck.probe target=http://10.0.4.21:8080/healthz status=503 latency_ms=5012 retries=3/3 last_error=\"upstream connect error or disconnect/reset before headers. reset reason: connection timeout\" node=lab-gpu-02 job=nightly-ingest cron=\"0 3 * * *\"",
    """
    Our stock price API wrapper keeps hitting 429s. Can you add exponential backoff with jitter?
    ```python
    import requests

    def get_quote(symbol):
        r = requests.get(f"https://api.example.com/v2/quote/{symbol}", timeout=5)
        r.raise_for_status()
        return r.json()["price"]
    ```
    """,
    """
    유전 알고리즘으로 머신 러닝 하이퍼파라미터 튜닝 중인데 fitness function이 매번 이상한 값을 반환해요.
    ```python
    def fitness(individual):
        lr, depth = individual
        model = build_model(lr=lr, depth=depth)
        score = cross_val_score(model, X, y, cv=5).mean
        return score
    ```
    selection 단계에서 TypeError도 가끔 나요.
    """,
    "How do I write a pytest that exercises the code path where the retry budget runs out? A sketch is fine.",
    "트리에서 parent nodes 따라 올라가면서 공통 조상 찾는 함수가 필요해요. Swift로, 각 노드가 weak var parent 갖는 구조로요. 클래스 하나가 책임을 너무 많이 지지 않게 나눠주세요.",
    """
    Got this crash report from TestFlight, on the flight time logger screen:
    ```
    Exception Type:  EXC_BREAKPOINT (SIGTRAP)
    Crashed Thread:  0

    Thread 0 Crashed:
    0   LabLog          0x0000000102f1a4c8 closure #1 in FlightTimeLogger.append(_:) + 340 (FlightTimeLogger.swift:73)
    1   LabLog          0x0000000102f19e10 FlightTimeLogger.flush() + 96 (FlightTimeLogger.swift:112)
    2   Foundation      0x00000001a3b2c1f0 __NSFireTimer + 64
    3   CoreFoundation  0x00000001a29d5c84 __CFRUNLOOP_IS_CALLING_OUT_TO_A_TIMER_CALLBACK_FUNCTION__ + 32
    ```
    Line 73 is `let last = samples.last!`. The timer fires every 2 seconds.
    """,
    """
    booking API 연동하는 Node 서버에서 가끔 이게 떠요.
    ```
    UnhandledPromiseRejection: Error: read ECONNRESET
        at TLSSocket.socketOnEnd (node:_http_client:524:23)
        at TLSSocket.emit (node:events:531:35)
        at endReadableNT (node:internal/streams/readable:1698:12)
        at process.processTicksAndRejections (node:internal/process/task_queues:90:21)
    ```
    재시도 로직은 어디에 넣는 게 맞을까요? axios interceptor 쪽이 나을지 서비스 레이어가 나을지 궁금해요.
    """,
]

// The facts as saved: fixed ids (their first 8 characters differ, as the prompt shows those) and one saved day.
func recallData() -> MemoryData {
    var data = MemoryData()
    data.items = recallFacts.enumerated().map { i, fact in
        var item = MemoryItem(text: fact.text)
        item.id = UUID(uuidString: String(format: "%08x-0000-4000-8000-000000000000", 0xf0000001 + i))!
        item.createdAt = Date(timeIntervalSince1970: 1_780_000_000)
        item.scope = MemoryScope(rawValue: fact.scope)
        return item
    }
    return data
}

// How a way of giving facts does on the set: the share of needed (question, fact) pairs whose fact is in the given text,
// the questions that missed one, and the average length of the given text. The rule of memory plan 2-3 needs 90% or more.
func memoryRecall(_ questions: [RecallQuestion] = recallQuestions, _ give: (MemoryData, String) -> String) -> (hit: Double, missed: [String], chars: Int) {
    let data = recallData()
    let item = Dictionary(uniqueKeysWithValues: zip(recallFacts.map(\.key), data.items))
    var hits = 0, needed = 0, chars = 0, missed: [String] = []
    for question in questions {
        let given = give(data, question.text)
        chars += given.count
        let lost = question.needs.filter { !given.contains(item[$0]!.text) }
        hits += question.needs.count - lost.count; needed += question.needs.count
        if !lost.isEmpty { missed.append(question.text + " " + lost.joined(separator: ",")) }
    }
    return (Double(hits) / Double(needed), missed, chars / questions.count)
}

func testMemoryRecall() {
    let keys = Set(recallFacts.map(\.key))
    expect(recallFacts.count == 40 && keys.count == 40 && recallQuestions.count == 30
           && recallQuestions.allSatisfy { !$0.needs.isEmpty && $0.needs.allSatisfy(keys.contains) }
           && Set(recallQuestions.map(\.kind)) == ["research", "daily", "code", "style"]
           && Set(recallFacts.map(\.scope)) == ["core", "work", "personal"],
           "the recall set: 40 facts, 30 questions of four kinds, every needed fact one of them")
    let hangul = recallQuestions.filter { $0.text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } }.count
    expect(hangul >= 10 && recallQuestions.count - hangul >= 10, "Korean and English questions")
    // Today every fact fits in the budget, so every question gets all of them: the 100% the new rule is measured against.
    let data = recallData()
    var all = data; all.items = all.items.map { var item = $0; item.scope = nil; return item }
    expect(!MemoryStore.leavesOut(all, question: ""), "the 40 facts fit in itemsLimit (the rule before 2-3 gave them all)")
    let now = memoryRecall { data, question in
        var all = data; all.items = all.items.map { var item = $0; item.scope = nil; return item }
        return MemoryStore.rule(all, question: question)
    }
    expect(now.hit == 1 && now.missed.isEmpty, "the rule before 2-3 (every fact) gives every needed fact: \(now.missed)")
    // Memory plan 2-3: personal facts only where the message touches them (shared words or a personal topic).
    let new = memoryRecall { MemoryStore.rule($0, question: $1) }
    expect(new.hit >= 0.9 && new.chars < now.chars, "the rule with personal facts left out keeps 90% or more of the needed facts: \(new.missed)")
    // Review U3: and no less than the rule before it on this set (every fact, 100%): a later table change may not trade it away.
    expect(new.hit >= now.hit, "the rule with personal facts left out loses no needed fact of the 30 questions: \(new.missed)")
    let personal = recallFacts.filter { $0.scope == "personal" }.map(\.text)
    expect(recallQuestions.filter { $0.kind == "code" || $0.kind == "style" }.allSatisfy { q in
               let given = MemoryStore.rule(data, question: q.text)
               return !personal.contains(where: given.contains) && given.contains("(personal facts left out: \(personal.count), memory_search finds them)")
           } && MemoryStore.leavesOut(data, question: "이 pytest 테스트 고쳐"),
           "code and how-to-answer questions get no personal fact, say how many were left out, and offer memory_search")
    // Review U2: questions not seen when the table was made keep 90% or more, and 10% or fewer of the code and log
    // messages get a personal fact (their topic words are in code, logs or a technical sense).
    let freshHangul = freshQuestions.filter { $0.text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } }.count
    expect(freshQuestions.count == 20 && freshHangul == 10 && codeMessages.count == 15
           && freshQuestions.allSatisfy { !$0.needs.isEmpty && $0.needs.allSatisfy(keys.contains) },
           "the fresh set: 20 questions (10 Korean), 15 code and log messages")
    let fresh = memoryRecall(freshQuestions) { MemoryStore.rule($0, question: $1) }
    let wrong = codeMessages.filter { message in
        let given = MemoryStore.rule(data, question: message)
        return personal.contains(where: given.contains)
    }
    let wrongShare = Double(wrong.count) / Double(codeMessages.count)
    let holdout = memoryRecall(holdoutQuestions) { MemoryStore.rule($0, question: $1) }
    expect(codeMessages.filter { message in
               personal.contains(where: MemoryStore.localFacts(data, question: message, limit: data.items.count).related.contains)
           }.count <= wrong.count, "a model on this Mac gets no more personal facts on code and log messages than a chat")
    expect(fresh.hit >= 0.9, "questions written without the topic table keep 90% or more: \(fresh.missed)")
    expect(holdout.hit >= 0.6, "the unseen 20 questions (the table never tuned to them) do not fall below 60%: \(holdout.missed)")
    expect(wrongShare <= 0.1, "10% or fewer code and log messages get a personal fact: \(wrong.map { String($0.prefix(60)) })")
    expect(MemoryStore.personalTopics("14 in-flight requests, game_state, gamepad, scheduler, stock.price").isEmpty
           && MemoryStore.personalTopics("일정 시간마다 저장, 일정한 간격, 머신 러닝, 헬스 체크가 실패").isEmpty
           && MemoryStore.personalTopics("cron schedule, game loop, stock price API, time of flight, round trip").isEmpty
           && MemoryStore.personalTopics("고쳐 줘\n```\n점심 메뉴 커피 travel\n```").isEmpty
           && MemoryStore.personalTopics("\(String(repeating: "x", count: 200)) coffee").isEmpty
           && MemoryStore.personalTopics("  at main (game.js:12:5) hotel").isEmpty
           && MemoryStore.personalTopics("고쳐 줘\nTraceback (most recent call last):\n  File \"trip.py\", line 3, in <module>\n    book_hotel(lunch)\nNameError: name 'lunch' is not defined").isEmpty
           && MemoryStore.personalTopics("WARN pool: 3 in-flight, retry the lunch job\n2026-12-06 10:00:01 hotel sync done").isEmpty
           && MemoryStore.personalTopics("```let x = 1``` 점심 추천").count == 1
           && MemoryStore.personalTopics("```\n~~~ coffee\n```\n점심 추천").count == 1
           && !MemoryStore.personalTopics("Info about flights to Seoul?").isEmpty
           && MemoryStore.personalTopics("configure the server to listen to port 8080, first contentful paint is slow").isEmpty
           && MemoryStore.personalTopics("목요일 group meeting 발표, Monday to Friday cron, 1550 nm 근처 피크, 잠만 이 에러").isEmpty
           && !MemoryStore.personalTopics("Plan my Tuesday schedule").isEmpty && !MemoryStore.personalTopics("내일 일정 짜 줘").isEmpty
           && !MemoryStore.personalTopics("video games for the weekend").isEmpty && !MemoryStore.personalTopics("flights to Seoul").isEmpty,
           "topic words only in the user's own words, as whole words; broad ones only in a phrase; other meanings left out")
    // Review U2 (Korean): broad Korean words only in a phrase too; as code words they bring nothing.
    expect(MemoryStore.personalTopics("일정 목록 화면 열 때 크래시, 게임 루프 고쳐, 주식 시세 API 래퍼, 채권 가격 데이터 파싱").isEmpty
           && !MemoryStore.personalTopics("주식 팔까 고민이야").isEmpty && !MemoryStore.personalTopics("주말 일정 어때?").isEmpty
           && !MemoryStore.personalTopics("할만한 게임 추천해줘").isEmpty && !MemoryStore.personalTopics("일정을 짜 줘").isEmpty,
           "Korean broad words (일정, 게임, 주식, 채권) only in a phrase")
    // Review U1: a long message typed without line breaks is the user's own words; a long log line is not.
    let longProse = String(repeating: "오늘은 연구실에서 하루 종일 측정을 했고 내일도 비슷할 것 같은데 ", count: 6) + "점심 뭐 먹을지 추천해 줘"
    expect(longProse.count > 200 && !longProse.contains("\n") && MemoryStore.personalTopics(longProse).count == 1
           && MemoryStore.personalTopics("lunch job failed: route=/api/v1/lunch/confirm, upstream=lunch-api.internal:8443, pid=48211, worker=3, drain_policy=hard, oldest_request_age_ms=28412, retries=3/3, last_error=\"upstream connect error\" node=lab-gpu-02 job=nightly cron=\"0 3 * * *\"").isEmpty,
           "a long line that reads as sentences keeps its topic words; a long key=value log line does not")
    // For reference only (not checked): what a model on this Mac gets (localFacts: no fact without a match, even work ones).
    let related = memoryRecall { data, question in
        let facts = MemoryStore.localFacts(data, question: question, limit: data.items.count)
        return (facts.fixed + facts.related).joined(separator: "\n")
    }
    print(String(format: "PASS: memory recall, 30 questions × 40 facts: before (every fact) %.0f%%, %d characters on average; after (personal only when related) %.0f%%, %d characters; a model on this Mac (localFacts, reference) %.0f%%, %d characters; fresh 20 questions recall %.0f%%, 15 code/log messages wrongly given personal facts %.0f%%; unseen 20 (floor 60%%) %.0f%%",
                 now.hit * 100, now.chars, new.hit * 100, new.chars, related.hit * 100, related.chars, fresh.hit * 100, wrongShare * 100, holdout.hit * 100))
    print("  fresh missed: \(fresh.missed); code wrongly given: \(wrong.map { String($0.prefix(40)) }); unseen missed: \(holdout.missed)")
}
