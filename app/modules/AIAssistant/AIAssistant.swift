import Foundation
import CryptoKit
import AIAccounts
import AILocalization

// AIAssistant: the assistant's one lane (a conversation that only grows), its self (name, manner, own notes), its
// memory files (rules, open loops, day notes), its wakes and plans, and which tools each of its turns may use.
// The loop lives here, not in the model: the app wakes the assistant briefly, builds its context from these files, runs
// one fresh (stateless) turn and keeps what it said. The App supplies the engine (runTurn), usage, Mail and the screens'
// places (docs/ASSISTANT.md).

public struct LaneMessage: Codable, Identifiable, Equatable {
    public enum Kind: String, Codable { case user, assistant, brief, plan, rule, link, note }
    public var id: UUID
    public var at: Date
    public var kind: Kind
    public var text: String
    public var engine: String? = nil      // which AI answered ("Claude (개인)"): never hidden, the user knows where data went
    public var trigger: String? = nil     // why the assistant woke: user, brief, evening, night, wake, mail, todo
    public var device: String? = nil      // where the user wrote it (a Mac's name, "iPhone")
    public var plan: UUID? = nil          // the plan card this message shows
    public var forgotten: Bool? = nil     // "잊기": the text is gone, the place stays
    public var chips: [LaneChip]? = nil   // what this turn changed (a setting, a fact): shown under it with an undo
    public var pictures: [UUID]? = nil    // the user's pictures (AssistantStore pictures/<id>.png); forgetting deletes them
    public var handoff: String? = nil     // another engine took the turn over: "Claude (개인) 로그인 풀림 → Claude (학교) 넘겨받음"
    public var web: LaneWebActivity? = nil
    public var research: LaneResearch? = nil   // a clean web run's start (goal, places taken out) or result
    public init(id: UUID = UUID(), at: Date = Date(), kind: Kind, text: String, engine: String? = nil, trigger: String? = nil,
                device: String? = nil, plan: UUID? = nil) {
        self.id = id; self.at = at; self.kind = kind; self.text = text; self.engine = engine; self.trigger = trigger
        self.device = device; self.plan = plan
    }
    public var isForgotten: Bool { forgotten == true }
    public var pictureIDs: [UUID] { isForgotten ? [] : pictures ?? [] }

    func contextText(limit: Int) -> String {
        let body = String(text.prefix(limit))
        guard let web, web.skippedCount > 0 else { return body }
        let heading = L("못 연 링크 \(web.skippedCount)개 (외부 데이터)", "Links not opened (\(web.skippedCount), outside data)")
        let urls = web.skippedURLs.map(\.debugDescription).joined(separator: ", ")
        let note = heading + " · " + urls + (web.skippedCount > web.skippedURLs.count ? " …" : "")
        return kind == .note && text == "…" ? note : body + "\n" + note
    }
}

// The part of a finished turn's web ledger shown beneath its message on Mac and iPhone.
public struct LaneWebActivity: Codable, Equatable {
    public struct Source: Codable, Equatable {
        public let title: String
        public let url: String
    }
    public let searchCount: Int
    public let fetchCount: Int
    public let sources: [Source]
    public let skippedCount: Int
    public let skippedURLs: [String]    // a short preview, kept as plain text

    init?(_ ledger: AssistantCenter.WebLedger) {
        var seen = Set<String>()
        let skipped = ledger.solo ? ledger.skippedURLs.filter { seen.insert($0).inserted } : []
        guard ledger.searchCount > 0 || ledger.fetchCount > 0 || !ledger.sources.isEmpty || !skipped.isEmpty else { return nil }
        searchCount = ledger.searchCount
        fetchCount = ledger.fetchCount
        sources = ledger.sources.map { Source(title: $0.title, url: $0.url) }
        skippedCount = skipped.count
        skippedURLs = skipped.prefix(5).map { String($0.prefix(200)) }
    }
}

// A line under an answer: "설정 바꿈 …" or "기억함 …", with its undo (the setting's log entry or the fact's id).
public struct LaneChip: Codable, Equatable, Identifiable {
    public enum Kind: String, Codable { case setting, fact }
    public var kind: Kind
    public var id: String
    public var text: String
    public init(kind: Kind, id: String, text: String) { self.kind = kind; self.id = id; self.text = text }
}

// One open loop: who waits for what from whom, until when. Mail bodies are never kept, only a reference and a line.
public struct LedgerItem: Codable, Identifiable, Equatable {
    public enum Kind: String, Codable, CaseIterable { case waitingOn, owe, deadline, watch }
    public enum State: String, Codable { case open, done, dropped }
    public var id: String
    public var kind: Kind
    public var who: String
    public var what: String
    public var due: Date? = nil
    public var source: String? = nil      // "mail:<id>", "user", "todo:<id>"
    public var tainted: Bool = false      // came from outside writing (a mail, a message)
    public var state: State = .open
    public var note: String? = nil
    public var created: Date
    public var updated: Date
    public var nextCheck: Date? = nil
    public var fromMessage: UUID? = nil   // the lane message it came from (forgetting that message removes it)
}

// A time the assistant is woken: one it set itself (schedule_wake) or one an event left (a mail that matters).
public struct AssistantWake: Codable, Identifiable, Equatable {
    public enum Kind: String, Codable { case wake, mail, todo }
    public var id: String
    public var at: Date
    public var kind: Kind
    public var reason: String
    public var payload: String? = nil
    public var tainted: Bool = false
}

// "이 일을 이렇게 돌릴게": the assistant proposes; only the user starts it, and exactly what was approved runs.
public struct AssistantPlan: Codable, Identifiable, Equatable {
    // tool: one exact tool call the assistant could not make alone (action Tool, Arguments); access: it asks for a tool
    // that is off (action Tool), the user picks how long on the card (AssistantGrant.Scope).
    public enum Mode: String, Codable { case chat, todo, calendar, notion, settings, tool, access }
    // What the approved work may do; the user picks it on the card (not part of the fixed fields): opinion reads and
    // answers once, work runs as a normal chat or TODO under the app's usual rules and cards. research is the clean web
    // run (AssistantResearch.swift): never on a card, started by the app itself with the web tools only.
    public enum Access: String, Codable, CaseIterable { case opinion, work, research }
    public enum State: String, Codable { case proposed, approved, rejected, started, done, failed }
    public var id: UUID
    public var created: Date
    public var goal: String
    public var done: String               // how to know it is finished
    public var mode: Mode
    public var project: String? = nil     // a TODO's project (by name, as the card shows it)
    public var board: String? = nil       // that board's id, fixed at proposal: a renamed board never takes the work
    public var engine: String? = nil      // which AI should do it (an account's name), nil: the usual pick
    public var action: [String: String]? = nil
    public var engineName: String? = nil
    public var folders: [String]? = nil
    public var readFolders: [String] { folders ?? [] }
    public var why: String                // what led to it (the card's 계기)
    public var tainted: Bool              // outside writing led to it: shown with ⚠ and never started without the user
    public var state: State = .proposed
    public var hash: String = ""          // of the fields above, fixed at proposal; a changed plan is a new plan
    public var link: String? = nil        // the chat or TODO it became
    public var result: String? = nil
    public var decided: Date? = nil
    public var access: Access? = nil      // chosen when approved
    public var auto: Bool? = nil          // approved by an automation the user agreed to (AssistantSettings.autoRoutines)

    public var fingerprint: String {
        let actions = action ?? [:]
        var fields = [goal, done, mode.rawValue, project ?? "", engine ?? "", engineName ?? "", why, tainted ? "1" : "0"]
        fields += [String(readFolders.count)] + readFolders
        fields += [String(actions.count)] + actions.keys.sorted().flatMap { [$0, actions[$0] ?? ""] }
        if let board { fields += ["board", board] }
        let payload = fields.map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(payload.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// The assistant's self: the user names it and gives its manner, and can change both at any time. The engine is
// interchangeable; the self is not.
public struct AssistantPersona: Codable, Equatable {
    public var name: String
    public var role: String       // identity: who it is to the user
    public var manner: String     // soul: tone, character, what it does not do
    public var setupDone: Bool
    public init(name: String = "", role: String = "", manner: String = "", setupDone: Bool = false) {
        self.name = name; self.role = role; self.manner = manner; self.setupDone = setupDone
    }
    public var shownName: String { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? L("비서", "Assistant") : name }

    public struct Preset: Identifiable, Equatable {
        public let id: String
        public let title: String
        public let manner: String
    }
    // The first-run choices; the user can also write their own.
    public static var presets: [Preset] {
        [Preset(id: "quiet", title: L("조용함 · 반말", "Quiet · casual"),
                manner: L("조용하고 짧게 말한다. 확실할 때만 먼저 말을 건다. 반말. 칭찬과 인사말은 하지 않는다.",
                          "Quiet and brief. Speaks first only when sure. Casual tone. No praise or greetings.")),
         Preset(id: "warm", title: L("다정함 · 반말", "Warm · casual"),
                manner: L("다정하지만 군더더기 없이 말한다. 반말. 바쁜 날에는 더 짧게.",
                          "Warm but to the point. Casual tone. Shorter on busy days.")),
         Preset(id: "formal", title: L("정중함 · 존댓말", "Polite · formal"),
                manner: L("정중한 존댓말로 간결하게 말한다. 확실하지 않으면 그렇다고 말한다.",
                          "Polite and concise. Says so when unsure.")),
         Preset(id: "blunt", title: L("직설 · 반말", "Blunt · casual"),
                manner: L("직설적으로 핵심만 말한다. 틀린 가정은 바로 지적한다. 반말.",
                          "Blunt, only the point. Calls out wrong assumptions at once. Casual tone."))]
    }
}

public struct AssistantSettings: Codable, Equatable {
    public var engines: [String] = []          // account ids in the user's order; empty: personal Claude first, then the rest
    public var floor: Double = 10              // % an engine must keep for the user (AutoPick's chat bar)
    public var briefOn = true
    public var briefTime = 8 * 60              // minutes after midnight
    public var eveningOn = true
    public var eveningTime = 18 * 60
    public var nightOn = true
    public var nightTime = 23 * 60 + 30
    public var quietFrom = 23 * 60             // no push between these; the brief carries it
    public var quietTo = 8 * 60
    public var dailyWakes = 30                 // background turns a day at most
    public var calendarName: String? = nil     // before 2026-12: the calendar for block cards (blocks are a calendar server's tool now)
    // The Notion targets before 2026-12: read once into two added sources and a routine's tools (movingNotion), then nil.
    public var meetingNotesSource: String? = nil
    public var meetingNotesTitle: String? = nil
    public var todoSource: String? = nil
    public var todoTitle: String? = nil
    public var calendarWatch: Bool? = false
    public var quotaWatch: Bool? = false
    public var jobWatch: Bool? = false
    public var mailWatch = false               // read new mail's headers every few minutes (AI Face)
    public var mailMinutes = 10                // before 2026-12 (AI Face's mail, now an added source with its own period)
    public var important: [String] = []        // senders or words that always matter (rules beside rules.md)
    public var readFolders: [String] = []      // folders the assistant may read (never write)
    // Added later: optional, so an older settings.json still reads (a missing key is the default).
    public var pastDays: Int? = nil            // the board remembers this many days back
    public var futureDays: Int? = nil          // and this many ahead
    public var sources: [String]? = nil        // what is synced into the board (AssistantSource raw values)
    public var digest: String? = nil           // who digests changes: auto (local first), local, cloud, off
    public var digestCloud: Int? = nil         // cloud digests a day at most
    public var notionMinutes: Int? = nil       // before 2026-12 (movingNotion)
    public var chatSettings: Bool? = nil       // the assistant may change these from the lane (only the window turns it off/on)
    public var autoRoutines: [String]? = nil   // routine kinds the user let run without a card (calendar; meetingNotes, notionTodo before 2026-12)
    public var activityLog: Bool? = nil        // 활동: keep a record of each turn (runs/); only the window switches it
    // The user's routines and added sources (AssistantRoutines.swift). nil in a settings.json from before them: the old
    // fixed switches above (brief, evening, night, the watches) are read once into the same rows (AssistantRoutine.legacy).
    public var routines: [AssistantRoutine]? = nil
    public var feeds: [AssistantFeed]? = nil
    public var everyMinimum: Int? = nil        // the shortest "every N" a routine may have (minutes)
    public var enginesOff: [String]? = nil     // account ids the assistant never uses (they keep their place in the order)
    public var webEnabled: Bool? = nil       // nil: on
    public var webTrustedSites: [String]? = nil
    public var webSearch: String? = nil        // web_search's way: auto (SearXNG, else an isolated AI search), searxng, ai
    public var webAISearchDaily: Int? = nil    // isolated AI searches a day at most (they use subscription usage)
    public var soloWebSearch: Bool? = nil      // a turn nobody watches may search (nil: yes)
    public var soloWebFetch: Bool? = nil       // and open the user's or its searches' addresses (nil: yes)
    // A new install reads only the TODO board; anything else is an added source (an outside server's read tool).
    public init() { routines = AssistantRoutine.starter; sources = [AssistantSource.todo.rawValue] }

    public var past: Int { pastDays ?? 14 }
    public func isOff(_ engine: String) -> Bool { enginesOff?.contains(engine) == true }
    public var future: Int { futureDays ?? 60 }
    public var synced: [AssistantSource] { AssistantSource.builtIn.filter { (sources ?? [$0.rawValue]).contains($0.rawValue) } }
    public var digestMode: String { digest ?? "auto" }
    public var cloudDigests: Int { digestCloud ?? 20 }
    public var usesWeb: Bool { webEnabled ?? true }
    public var trustedWebSites: [String] {
        (webTrustedSites ?? []).filter {
            $0.range(of: #"\A[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+\z"#,
                     options: .regularExpression) != nil
        }
    }
    public var webSearchMode: String { webSearch ?? "auto" }
    public var aiSearchesPerDay: Int { webAISearchDaily ?? 30 }
    public var soloSearches: Bool { soloWebSearch ?? true }
    public var soloFetches: Bool { soloWebFetch ?? true }
    public var chatCanChange: Bool { chatSettings ?? true }
    public var automatic: [String] { autoRoutines ?? [] }
    public var logsActivity: Bool { activityLog ?? true }
    public var routineList: [AssistantRoutine] { AssistantRoutine.withNight(routines ?? AssistantRoutine.legacy(self)) }
    public var feedList: [AssistantFeed] { feeds ?? [] }
    public var minEvery: Int { min(max(everyMinimum ?? 60, AssistantLimits.everyMinutes.lowerBound), AssistantLimits.everyMinutes.upperBound) }
    public func routine(_ id: String) -> AssistantRoutine? { routineList.first { $0.id == id } }
    public func feed(_ id: String) -> AssistantFeed? { feedList.first { $0.id == id } }
    // A source by the name the user gave it (a feed), else its own.
    public func title(of source: AssistantSource) -> String {
        source.feedID.flatMap { id in feed(id)?.title } ?? source.title
    }
    // Every source that can be read: the TODO board, then the user's feeds.
    public var allSources: [AssistantSource] { AssistantSource.builtIn + feedList.map(\.source) }
}

// What the app reads on its own (no AI, no quota) and keeps as snapshots for the board: the TODO board, and "feed-<id>"
// for a read the user added (AssistantFeed, an outside MCP server's read tool with fixed arguments, AI Face's calendar or
// mail among them). A string underneath, so snapshots, digest lines and settings written before feeds existed read the
// same. Built in before 2026-12 and still decoded, never read: "notion" (two fixed databases), and AI Face's calendar,
// mail, iMessage, KakaoTalk and marked "face-<id>" reads (movingFace made them added sources of the "ai-face" server).
public struct AssistantSource: RawRepresentable, Codable, Hashable {
    public let rawValue: String
    public init?(rawValue: String) {
        let feed = rawValue.hasPrefix("feed-") && AssistantFeed.validID(String(rawValue.dropFirst(5)))
        guard feed || Self.legacy.contains(rawValue) || rawValue.hasPrefix("face-") || Self.builtIn.contains(where: { $0.rawValue == rawValue }) else { return nil }
        self.rawValue = rawValue
    }
    private init(_ raw: String) { rawValue = raw }
    public static let todo = Self("todo"), notion = Self("notion")
    static let legacy: Set<String> = ["notion", "calendar", "mail", "messages", "kakao"]
    public static let builtIn: [AssistantSource] = [.todo]
    public static var allCases: [AssistantSource] { builtIn }
    public static func feed(_ id: String) -> AssistantSource { Self("feed-" + id) }
    public var feedID: String? { rawValue.hasPrefix("feed-") ? String(rawValue.dropFirst(5)) : nil }
    // Someone else's writing (mail, messages, pages, a chat app): the TODO board is the app's record.
    // An added source follows its server's mark (Settings → MCP ⋯ "Assistant: Treat as Others' Writing", AssistantPolicy.serverOutside).
    public var outside: Bool { self != .todo }
    public func outside(in settings: AssistantSettings) -> Bool {
        guard let id = feedID else { return outside }
        return settings.feed(id).map { AssistantPolicy.serverOutside($0.server) } ?? true
    }
    public var title: String {
        switch rawValue {
        case "calendar": return L("캘린더", "Calendar")
        case "mail": return L("메일", "Mail")
        case "notion": return "Notion"
        case "todo": return "TODO"
        case "messages": return "iMessage"
        case "kakao": return L("카카오톡", "KakaoTalk")
        default: return rawValue
        }
    }
}

// Whether the app can read a source now, as the App sees it (the outside server for an added source). A source that is
// not ready is not read at all (no failure piles up on the board), its ticks stay, its old lines stay marked with when
// they were last read, and reading starts again once it is ready.
public enum AssistantSourceState: String, Codable {
    case ready, serverMissing, serverOff
    public var isReady: Bool { self == .ready }
    public var why: String {
        switch self {
        case .ready: return ""
        case .serverMissing: return L("서버 없음", "no such server")
        case .serverOff: return L("서버가 꺼졌거나 비서가 안 씀", "server off or not used by the assistant")
        }
    }
}

public enum AssistantFailure: Error, Equatable { case noEngine, failed(String) }
