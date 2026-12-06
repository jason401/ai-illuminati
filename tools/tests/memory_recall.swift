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
func memoryRecall(_ give: (MemoryData, String) -> String) -> (hit: Double, missed: [String], chars: Int) {
    let data = recallData()
    let item = Dictionary(uniqueKeysWithValues: zip(recallFacts.map(\.key), data.items))
    var hits = 0, needed = 0, chars = 0, missed: [String] = []
    for question in recallQuestions {
        let given = give(data, question.text)
        chars += given.count
        let lost = question.needs.filter { !given.contains(item[$0]!.text) }
        hits += question.needs.count - lost.count; needed += question.needs.count
        if !lost.isEmpty { missed.append(question.text + " " + lost.joined(separator: ",")) }
    }
    return (Double(hits) / Double(needed), missed, chars / recallQuestions.count)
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
    let personal = recallFacts.filter { $0.scope == "personal" }.map(\.text)
    expect(recallQuestions.filter { $0.kind == "code" || $0.kind == "style" }.allSatisfy { q in
               let given = MemoryStore.rule(data, question: q.text)
               return !personal.contains(where: given.contains) && given.contains("(personal facts left out: \(personal.count), memory_search finds them)")
           } && MemoryStore.leavesOut(data, question: "이 pytest 테스트 고쳐"),
           "code and how-to-answer questions get no personal fact, say how many were left out, and offer memory_search")
    // For reference only (not checked): what a model on this Mac gets (localFacts: no fact without a match, even work ones).
    let related = memoryRecall { data, question in
        let facts = MemoryStore.localFacts(data, question: question, limit: data.items.count)
        return (facts.fixed + facts.related).joined(separator: "\n")
    }
    print(String(format: "PASS: memory recall, 30 questions × 40 facts: before (every fact) %.0f%%, %d characters on average; after (personal only when related) %.0f%%, %d characters; a model on this Mac (localFacts, reference) %.0f%%, %d characters",
                 now.hit * 100, now.chars, new.hit * 100, new.chars, related.hit * 100, related.chars))
}
