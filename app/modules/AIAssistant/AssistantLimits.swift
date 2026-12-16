import Foundation
import AILocalization

// What the app keeps fixed, in one place: the loop's checks, the settings window's 🔒 list and the chat settings tool's
// range checks all read these, so they can never disagree. The user's own choices live in AssistantSettings.
public enum AssistantLimits {
    public static let minGap: TimeInterval = 600                  // between background turns (the user's turns never wait)
    public static let dailyWakes = 1...200                        // the user picks within this; 200 keeps a bad value from burning quota
    public static let wakeAhead: ClosedRange<TimeInterval> = 600...(7 * 86_400)   // the assistant's own wakes
    public static let openWakes = 20, openLedger = 50, openPlans = 10
    public static let feedMinutes = 5...1440                      // how often an added source is read
    public static let everyMinutes = 10...1440                    // the shortest "every N" the user may allow (AssistantSettings.everyMinimum)
    public static let routines = 40, feeds = 20                   // rows in each list
    public static let pastDays = 1...60, futureDays = 7...120     // what the board remembers around today
    public static let digestCloudDaily = 0...50                   // cloud digests a day (separate from wakes)
    public static let webAISearchDaily = 0...200                  // isolated AI web searches a day
    public static let turnSeconds: TimeInterval = 300             // one turn's engine run (web pages and an AI search fit)
    public static let floor = 0.0...95.0                          // % an engine keeps for the user
    public static let contextChars = 56_000                       // one turn's prompt
    public static let pictures = 4                                // a user message's pictures
    public static let pictureEdge = 1600                          // their longest side once saved (1024 when the PNG is still too big)
    public static let boardChars = 12_000                         // the board (now.md), about 3k tokens
    public static let factsKept = 3_000                           // facts on file; the oldest expired ones leave first
    public static let digestItems = 60                            // changed lines one digest reads
    public static let progressRecheck: TimeInterval = 30 * 86_400 // progress nobody confirmed this long is checked again
    public static let statusRecheck: TimeInterval = 14 * 86_400   // a status goes stale sooner
    public static let forgetUndo: TimeInterval = 30 * 86_400      // a forgotten fact can come back this long (facts-history.jsonl)
    public static let disputeAgain: TimeInterval = 7 * 86_400     // a disagreement the user was asked about waits this long
    static let userWebSearches = 5, userWebReads = 6
    static let soloWebCalls = 3                                  // separate search and read counts
    static let privateWebQueryChars = 120
    public static let researchGoalChars = 600                     // a clean web run's goal
    static let researchPerTurn = 3                                // clean web runs one turn may start
    public static let researchSeconds: TimeInterval = 600         // one clean web run's engine run
    public static let researchCalls = 30                          // its web_search and web_fetch calls together
    public static func recheck(_ kind: AssistantFact.Kind) -> TimeInterval? {
        switch kind { case .progress: return progressRecheck; case .status: return statusRecheck; default: return nil }
    }

    // The window's 🔒 list (the user reads it; nothing here can be changed from the window or the chat).
    public static var locked: [String] {
        [L("백그라운드 turn 사이 최소 \(Int(minGap / 60))분", "At least \(Int(minGap / 60)) minutes between background turns"),
         L("하루 자동 실행은 최대 \(dailyWakes.upperBound)회", "At most \(dailyWakes.upperBound) automatic turns a day"),
         L("동기화 최소 간격: 추가 출처 \(feedMinutes.lowerBound)분", "Shortest sync: added sources \(feedMinutes.lowerBound) min"),
         L("반복 루틴은 \(everyMinutes.lowerBound)분보다 자주 못 돎, 루틴 \(routines)개·추가 출처 \(feeds)개까지", "Repeating routines \(everyMinutes.lowerBound) minutes apart at least; \(routines) routines and \(feeds) added sources at most"),
         L("밤 요약·기억 정리는 끌 수 없음 (기억이 여기에 기대서, 시각만 바꿈)", "The night summary and memory tidy cannot be turned off (memory depends on it; only its time changes)"),
         L("추가 출처는 읽기 도구만, 정한 인자 그대로", "Added sources use read tools only, with the fixed arguments"),
         L("자기 예약은 10분 뒤 ~ 7일 뒤, 열린 예약 \(openWakes)개까지", "Own wakes 10 minutes to 7 days ahead, \(openWakes) open at most"),
         L("한 번에 turn 하나", "One turn at a time"),
         L("외부 글은 데이터로만, 외부 글을 읽은 뒤엔 ‘항상 허용’도 한 번 묻기", "Outside writing is data only; after reading it, even always-allowed tools ask once"),
         L("비서는 도구 표를 스스로 못 바꿈 (설정 창이나 네가 승인한 카드로만)", "The assistant never changes the tool table itself (only Settings or a card you approve)"),
         L("외부 글로 깨어난 turn은 설정을 못 바꿈", "A turn woken by outside writing cannot change settings"),
         L("이름·말투는 비서 혼자 못 바꿈 (네가 말 건 turn에서 카드로만)", "The assistant never changes its own name or manner alone (only by your card in your own turn)"),
         L("대화로 설정 바꾸기 켜기·끄기는 이 창에서만", "Turning chat settings on or off only here"),
         L("맥락 \(contextChars / 1000)k자, 상황판 \(boardChars / 1000)k자 상한", "Context \(contextChars / 1000)k chars, board \(boardChars / 1000)k chars at most")]
    }
}
