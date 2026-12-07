import Foundation
import AILocalization
import AIWorkspace

// The assistant's own tools, offered only inside its turns (the room of a running turn): they write its files, nothing
// else. Calls arrive on the gateway's worker threads; the store is thread safe and lane messages go to the main thread.
public final class AssistantTools: ToolProvider {
    public static let shared = AssistantTools(center: { AssistantCenter.shared })
    private let center: () -> AssistantCenter
    init(center: @escaping () -> AssistantCenter) { self.center = center }
    public var active: Bool { true }
    public func tools() -> [[String: Any]] { [] }

    public func tools(context: ToolContext) -> [[String: Any]] {
        let center = center()
        guard let profile = center.profile(for: context.room) else { return [] }
        let skills = center.readSkill != nil && !center.skills().isEmpty ? [Self.skillRead] : []
        // The tools it cannot use now are named in the request tool's description (it cannot see them otherwise).
        let off = center.requestable()
        return (Self.definitions + skills).compactMap { tool in
            let name = tool["name"] as? String ?? ""
            guard AssistantPolicy.allows(name, profile: profile) && (name != "assistant_settings_set" || center.settings.chatCanChange)
                && (name != "assistant_user_fact_propose" || center.proposeUserFact != nil && center.answering(context.room) != nil) else { return nil }
            guard name == "assistant_request_access" else { return tool }
            guard !off.isEmpty else { return nil }
            var copy = tool
            let shown = off.prefix(60).joined(separator: ", ") + (off.count > 60 ? " (+\(off.count - 60) more)" : "")
            copy["description"] = (tool["description"] as? String ?? "") + " Off for you now: " + shown + "."
            return copy
        }
    }

    static func tool(_ name: String, _ description: String, _ properties: [String: [String: Any]] = [:], required: [String] = []) -> [String: Any] {
        ["name": name, "description": description,
         "inputSchema": ["type": "object", "properties": properties, "required": required] as [String: Any]]
    }
    static let text: [String: Any] = ["type": "string"]
    static let definitions: [[String: Any]] = [
        tool("assistant_schedule_wake", "Wake yourself later. at: ISO 8601 time, or in_minutes. reason is required and is what you will read when you wake. 10 minutes to 7 days ahead.",
             ["at": text, "in_minutes": ["type": "integer"], "reason": text], required: ["reason"]),
        tool("assistant_cancel_wake", "Cancel one of your scheduled wakes by id.", ["id": text], required: ["id"]),
        tool("assistant_wakes", "List your scheduled wakes."),
        tool("assistant_ledger_add", "Add an open loop to your ledger. kind: waitingOn (the user waits for someone), owe (someone waits for the user), deadline, watch. due: ISO 8601 date, optional. Never store mail bodies or secrets: one line.",
             ["kind": ["type": "string", "enum": LedgerItem.Kind.allCases.map(\.rawValue)], "who": text, "what": text, "due": text, "source": text, "note": text],
             required: ["kind", "who", "what"]),
        tool("assistant_ledger_update", "Change a ledger item: state open|done|dropped, due, note, next_check (ISO 8601).",
             ["id": text, "state": ["type": "string", "enum": ["open", "done", "dropped"]], "due": text, "note": text, "next_check": text], required: ["id"]),
        tool("assistant_ledger_list", "List the ledger (open items; all: true for closed ones too).", ["all": ["type": "boolean"]]),
        tool("assistant_search_lane", "Search older lane messages (the lane keeps everything; only the latest are in your context).",
             ["query": text, "limit": ["type": "integer"]], required: ["query"]),
        tool("assistant_propose_plan", "Propose work for a chat or a TODO; the user approves or declines a card in the lane. mode: chat (a new chat answers it) or todo (project work; give project by name). done: how to know it is finished. engine: an AI's account name, optional. why: what led to it.",
             ["goal": text, "done": text, "mode": ["type": "string", "enum": ["chat", "todo"]], "project": text, "engine": text, "why": text],
             required: ["goal", "done", "mode", "why"]),
        tool("assistant_propose_routine", "Propose one personal calendar work block or one new Notion page. Nothing is written until the user approves. Calendar start and end are local YYYY-MM-DDTHH:mm. Notion kind is meetingNotes or notionTodo; content will go to the configured data source.", [
            "kind": ["type": "string", "enum": ["calendar", "meetingNotes", "notionTodo"]], "title": text,
            "start": text, "end": text, "content": text
        ], required: ["kind", "title"]),
        tool("assistant_propose_rule", "Suggest a rule for the user's rules (only the user adds it, with a button in the lane).", ["rule": text, "why": text], required: ["rule"]),
        tool("assistant_self_note", "Add one line to your own notes (self.md): what you proposed and how it went, what you learned about working with the user.",
             ["note": text], required: ["note"]),
        tool("assistant_day_summary", "Write today's summary (decisions, done, declined proposals) into the day note; the night wake uses it.",
             ["summary": text], required: ["summary"]),
        tool("assistant_week_summary", "Write this week's summary (Sunday night): what moved, what was decided, what waits. Kept in weeks/ and shown next week.",
             ["summary": text], required: ["summary"]),
        tool("assistant_fact_add", "Remember one fact on the board: progress, a decision, a status, a deadline, a person's latest context or an event. One line. supersedes: the id of the fact it replaces (that one is closed, not deleted); without it, only a progress or status line replaces the current one with the same subject and kind; a changed decision, person, event or deadline needs its id here. valid_from: when an event or deadline is. valid_until: when it stops being true (ISO 8601), optional. from_user: true only when the user said this line in their message this turn; your inference, or what you read in a tool, leaves it false (it then ranks below the calendar and mail).",
             ["subject": text, "kind": ["type": "string", "enum": AssistantFact.Kind.allCases.map(\.rawValue)], "text": text, "supersedes": text,
              "valid_from": text, "valid_until": text, "from_user": ["type": "boolean"]], required: ["subject", "kind", "text"]),
        tool("assistant_user_fact_propose", "Propose one lasting fact about the user for the app's memory, which every AI of the app reads: a preference, a habit or who they are (\"회의는 화요일\", \"고수 싫어함\"). It is a candidate: the app's knowledge review decides, nothing is saved now. Progress, plans and schedules go to assistant_fact_add instead. One line in the user's language, no secrets. evidence: the user's own sentence in their message this turn, quoted word for word (8+ characters; a quote that matches no sentence of that message is refused). Not in a turn that read a mail, a message or other outside writing. At most one per turn.",
             ["text": text, "evidence": text], required: ["text"]),
        tool("assistant_fact_expire", "Close a fact that is no longer true (it stays on file as expired).", ["id": text, "why": text], required: ["id"]),
        tool("assistant_lookup", "Search everything on file beyond the board: facts (expired too), calendar/mail/Notion/TODO snapshots, week summaries and the lane. source: all, facts, calendar, mail, notion, todo, messages, weeks or lane.",
             ["query": text, "source": text, "limit": ["type": "integer"]], required: ["query"]),
        tool("assistant_request_access", "Ask the user to let you use a tool that is off for you now (switched off or blocked in the user's table, or off while you are alone). The user picks on a card: this once, today only, or always (the table itself, every chat). Nothing changes until then; the tool appears in a later turn. why: one line the user sees.",
             ["tool": text, "why": text], required: ["tool", "why"]),
        tool("assistant_settings_get", "Your settings as they are now: key, value, range, grade rule (a: applied at once in the user's turn, b: a card the user applies), lock. keys: optional list.",
             ["keys": ["type": "array", "items": text]]),
        tool("assistant_settings_set", "Ask to change settings. changes: [{key, value, expect}] where expect is the value you saw with assistant_settings_get (a mismatch is refused, nothing changes). The app decides: applied with an undo chip, a card for the user, or refused with the reason. why: one line the user sees.",
             ["changes": ["type": "array", "items": ["type": "object", "properties": ["key": text, "value": [:] as [String: Any], "expect": [:] as [String: Any]],
                                                     "required": ["key", "value", "expect"]] as [String: Any]], "why": text], required: ["changes"]),
    ]

    // Served here, since the assistant has no chat for SkillLink to find; listed only when there are skills.
    static let skillRead = tool("skill_read", "Read the body of one of the user's skills (listed under [Skills]) by name.", ["name": text], required: ["name"])

    static func ok(_ text: String) -> [String: Any] { ["content": [["type": "text", "text": text]], "isError": false] }
    static func failure(_ text: String) -> [String: Any] { ["content": [["type": "text", "text": text]], "isError": true] }
    static func json(_ value: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }
    static func date(_ value: Any?) -> Date? { parseDate(value)?.date }
    static func parseDate(_ value: Any?) -> (date: Date, dateOnly: Bool)? {
        guard let s = (value as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        let full = ISO8601DateFormatter()
        if let d = full.date(from: s) { return (d, false) }
        let local = DateFormatter(); local.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            local.dateFormat = format
            if let d = local.date(from: s) { return (d, format == "yyyy-MM-dd") }
        }
        return nil
    }

    public func call(_ name: String, _ arguments: [String: Any], context: ToolContext) -> [String: Any] {
        let center = center()
        guard let profile = center.profile(for: context.room) else { return Self.failure("Only the assistant's own turns have these tools.") }
        let store = center.store, now = center.now()
        let tainted = profile == .tainted || center.outsideInput(for: context.room)
        center.store.audit(["tool": name, "profile": profile.rawValue])
        do {
            switch name {
            case "assistant_schedule_wake":
                let at = Self.date(arguments["at"]) ?? (arguments["in_minutes"] as? Int).map { now.addingTimeInterval(Double($0) * 60) }
                guard let at else { return Self.failure("Give at (ISO 8601) or in_minutes.") }
                let wake = try store.scheduleWake(at: at, reason: arguments["reason"] as? String ?? "", tainted: tainted, now: now)
                center.changed()
                return Self.ok("Scheduled \(wake.id) at \(AssistantContext.stamp(wake.at)).")
            case "assistant_cancel_wake":
                return store.cancelWake(arguments["id"] as? String ?? "") ? Self.ok("Cancelled.") : Self.failure("No such wake.")
            case "assistant_wakes":
                return Self.ok(Self.json(store.wakes.map { ["id": $0.id, "at": AssistantContext.stamp($0.at), "reason": $0.reason] }))
            case "assistant_ledger_add":
                guard let kind = LedgerItem.Kind(rawValue: arguments["kind"] as? String ?? "") else { return Self.failure("kind: waitingOn, owe, deadline or watch.") }
                let who = (arguments["who"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                let what = (arguments["what"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                guard !who.isEmpty, !what.isEmpty else { return Self.failure("who and what are required.") }
                guard !Self.looksSecret(what), !Self.looksSecret(arguments["note"] as? String ?? "") else {
                    return Self.failure("That looks like a password or key; the ledger keeps no secrets.")
                }
                let item = try store.addLedger(kind: kind, who: String(who.prefix(120)), what: String(what.prefix(300)), due: Self.date(arguments["due"]),
                                               source: arguments["source"] as? String, tainted: tainted,
                                               note: (arguments["note"] as? String).map { String($0.prefix(300)) },
                                               fromMessage: center.answering(context.room), now: now)
                return Self.ok("Added \(item.id).")
            case "assistant_ledger_update":
                let id = arguments["id"] as? String ?? ""
                let changed = store.changeLedger(id, now: now) { item in
                    if let s = arguments["state"] as? String, let state = LedgerItem.State(rawValue: s) { item.state = state }
                    if let due = Self.date(arguments["due"]) { item.due = due }
                    if let note = arguments["note"] as? String, !Self.looksSecret(note) { item.note = String(note.prefix(300)) }
                    if let next = Self.date(arguments["next_check"]) { item.nextCheck = next }
                }
                return changed == nil ? Self.failure("No such ledger item.") : Self.ok("Updated \(id).")
            case "assistant_ledger_list":
                let list = arguments["all"] as? Bool == true ? store.ledger : store.openLedger
                return Self.ok(list.isEmpty ? "(empty)" : list.map(AssistantContext.line).joined(separator: "\n"))
            case "assistant_search_lane":
                let limit = min(max(arguments["limit"] as? Int ?? 10, 1), 30)
                let found = store.search(arguments["query"] as? String ?? "", limit: limit)
                return Self.ok(found.isEmpty ? "(nothing)" : found.map { "\(AssistantContext.stamp($0.at)) [\($0.kind.rawValue)] \($0.text.prefix(500))" }.joined(separator: "\n"))
            case "assistant_propose_plan":
                let goal = (arguments["goal"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !goal.isEmpty, let mode = AssistantPlan.Mode(rawValue: arguments["mode"] as? String ?? ""), [.chat, .todo].contains(mode) else {
                    return Self.failure("goal and mode (chat or todo) are required.")
                }
                let project = (arguments["project"] as? String)?.trimmingCharacters(in: .whitespaces)
                if mode == .todo && (project ?? "").isEmpty { return Self.failure("A todo plan needs its project's name.") }
                guard center.openPlans < 10 else { return Self.failure("10 plans already wait for the user; wait for answers first.") }
                var board: String?
                if mode == .todo, let project {
                    board = center.todoBoard?(project)
                    guard board != nil else { return Self.failure("No single personal TODO board is named \(project); use one of the listed names.") }
                }
                guard let scope = center.scope(context.room, requested: arguments["engine"] as? String) else { return Self.failure("That AI account is not available. Omit engine to use the current account.") }
                var plan = AssistantPlan(id: UUID(), created: now, goal: String(goal.prefix(1500)), done: String((arguments["done"] as? String ?? "").prefix(600)),
                                         mode: mode, project: project, engine: scope.engine, engineName: scope.name, folders: scope.folders,
                                         why: tainted ? "Outside input · " + String((arguments["why"] as? String ?? "").prefix(400))
                                             : String((arguments["why"] as? String ?? "").prefix(400)), tainted: tainted)
                plan.board = board
                plan.hash = plan.fingerprint
                guard center.propose(plan) else { return Self.failure("The plan could not be saved.") }
                return Self.ok("Proposed; the card is in the lane. The user decides.")
            case "assistant_request_access":
                let tool = (arguments["tool"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                guard let info = center.accessInfo(tool), center.requestable().contains(tool) else {
                    return Self.failure("\(tool) is not a tool you can ask for; use a name from this tool's description.")
                }
                guard center.openPlans < AssistantLimits.openPlans else { return Self.failure("Wait for the pending approvals.") }
                guard !center.store.plans.contains(where: { $0.mode == .access && $0.state == .proposed && $0.action?["Tool"] == tool }) else {
                    return Self.failure("A card for \(tool) already waits for the user.")
                }
                var action = ["Tool": tool]
                if info.irreversible { action["Irreversible"] = "yes" }
                if info.blocked { action["Blocked"] = "yes" }
                let why = String((arguments["why"] as? String ?? "").prefix(400))
                var plan = AssistantPlan(id: UUID(), created: now, goal: L("도구 권한 요청: ", "Tool access: ") + tool, done: "", mode: .access, action: action,
                                         why: tainted ? "Outside input · " + why : why, tainted: tainted)
                plan.hash = plan.fingerprint
                guard center.propose(plan) else { return Self.failure("The card could not be saved.") }
                return Self.ok("Asked; the card is in the lane. The user decides; until then the tool stays off.")
            case "assistant_propose_routine":
                guard center.openPlans < 10 else { return Self.failure("Wait for the pending approvals.") }
                return proposeRoutine(arguments, center: center, tainted: tainted, now: now)
            case "assistant_propose_rule":
                let rule = (arguments["rule"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rule.isEmpty else { return Self.failure("rule is required.") }
                center.post(LaneMessage(kind: .rule, text: String(rule.prefix(500)), trigger: "rule"))
                return Self.ok("Suggested; the user adds it or not.")
            case "assistant_self_note":
                let note = (arguments["note"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !note.isEmpty, !Self.looksSecret(note) else { return Self.failure("Empty, or it looks like a secret.") }
                store.addSelfNote(String(note.prefix(400)), at: now)
                return Self.ok("Noted.")
            case "assistant_week_summary":
                let summary = (arguments["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !summary.isEmpty, !Self.looksSecret(summary) else { return Self.failure("summary is required (no secrets).") }
                store.setWeekSummary(String(summary.prefix(4000)), for: now)
                return Self.ok("Saved.")
            case "assistant_fact_add":
                let subject = arguments["subject"] as? String ?? "", text = arguments["text"] as? String ?? ""
                guard let kind = AssistantFact.Kind(rawValue: arguments["kind"] as? String ?? "") else { return Self.failure("kind: " + AssistantFact.Kind.allCases.map(\.rawValue).joined(separator: ", ")) }
                guard !Self.looksSecret(subject + " " + text) else { return Self.failure("That looks like a password or key; facts keep no secrets.") }
                let message = center.answering(context.room)
                // The user's own word is replaced only in the user's turn, and not after outside writing was read in it.
                if let old = arguments["supersedes"] as? String, profile != .user || tainted, let replaced = store.facts.first(where: { $0.id == old }), replaced.rank == 3 {
                    return Self.failure("\(old) is the user's own word; only the user's turn replaces it, before any outside writing is read.")
                }
                let known = Set(store.facts.map(\.id))
                // The user's word only from the user's own message, in a turn that read no one else's writing; the rest is a guess.
                let fromUser = arguments["from_user"] as? Bool == true && profile == .user && message != nil && !tainted
                let from = Self.parseDate(arguments["valid_from"])
                let fact = try store.addFactRecord(subject: subject, kind: kind, text: text, validFrom: from?.date, validUntil: Self.date(arguments["valid_until"]),
                                                   dateOnly: from?.dateOnly,
                                                   source: message.map { "lane:" + $0.uuidString } ?? "assistant", tainted: tainted, by: fromUser ? "user" : "assistant",
                                                   supersedes: (arguments["supersedes"] as? String).flatMap { $0.isEmpty ? nil : $0 }, message: message,
                                                   keepUserWord: profile != .user || tainted, now: now)
                // The same current line came back: no chip, since undoing it would delete that older fact.
                if known.contains(fact.id) {
                    DispatchQueue.main.async { center.refreshBoard(center.now()) }
                    return Self.ok("Already remembered as \(fact.id).")
                }
                center.addChip(LaneChip(kind: .fact, id: fact.id, text: L("기억함: ", "Remembered: ") + "\(fact.subject) — \(fact.text)"), room: context.room)
                DispatchQueue.main.async { center.refreshBoard(center.now()) }
                if let old = (arguments["supersedes"] as? String)?.trimmingCharacters(in: .whitespaces), !old.isEmpty, fact.supersedes == nil {
                    return Self.ok("Remembered \(fact.id); \(old) is not on file, so nothing was closed.")
                }
                return Self.ok("Remembered \(fact.id).")
            case "assistant_user_fact_propose":
                guard let propose = center.proposeUserFact, AssistantPolicy.allows(name, profile: profile) else { return Self.failure("Not in this turn.") }
                // A mail or message read in this turn could have put the words in the assistant's mouth (review A6).
                guard !tainted else {
                    return Self.failure(L("메일·외부 글을 읽은 차례에는 사용자 사실 후보를 낼 수 없어요. 사용자에게 직접 물어보세요.",
                                          "A turn that read a mail or other outside writing cannot propose a user fact. Ask the user directly."))
                }
                let text = (arguments["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let question = center.answering(context.room).flatMap { id in store.recent(40).first { $0.id == id }?.text } ?? ""
                // The evidence is the user's own sentences only, never the model's words (a mail's subject or sender could be in them).
                let quote = arguments["evidence"] as? String ?? ""
                guard Self.plain(quote).count >= Self.quoteMinimum else {
                    return Self.failure(L("evidence에 이번 메시지에서 사용자가 쓴 문장을 \(Self.quoteMinimum)자 이상 그대로 인용하세요.",
                                          "evidence: quote the user's own sentence from their message this turn, at least \(Self.quoteMinimum) characters."))
                }
                let evidence = Self.userWords(quote, from: question)
                guard !evidence.isEmpty else {
                    return Self.failure(L("인용이 이번 사용자 메시지의 어느 문장과도 맞지 않아 후보를 내지 않았어요. 사용자가 직접 쓴 문장만 근거가 됩니다.",
                                          "The quote matches no sentence of the user's message this turn, so nothing was proposed. Only the user's own sentence is evidence."))
                }
                // Read again: a mail read in parallel with this call marks the candidate, and the review sends it to the user only.
                if let why = propose(text, "\(AssistantContext.stamp(now)) " + evidence, context.room, question, center.outsideInput(for: context.room)) {
                    return Self.failure(why)
                }
                store.dayLine(L("사용자 사실 후보 올림: ", "Proposed a user fact: ") + String(text.prefix(120)), at: now)
                return Self.ok("Proposed for the knowledge review; not saved yet.")
            case "skill_read":
                guard let read = center.readSkill, let body = read(arguments["name"] as? String ?? "") else { return Self.failure("No such enabled skill.") }
                return Self.ok(body)
            case "assistant_fact_expire":
                let id = arguments["id"] as? String ?? ""
                let keepUsers = profile != .user || tainted
                guard store.expireFact(id, at: now, unless: { keepUsers && $0.rank == 3 }) else {
                    return Self.failure("No such current fact\(keepUsers ? ", or it is the user's own word (only the user's turn closes it)" : "").")
                }
                DispatchQueue.main.async { center.refreshBoard(center.now()) }
                return Self.ok("Expired \(id).")
            case "assistant_lookup":
                let limit = min(max(arguments["limit"] as? Int ?? 20, 1), 50)
                let found = store.lookupHits(arguments["query"] as? String ?? "", source: arguments["source"] as? String ?? "all", limit: limit, now: now)
                // Mail, Notion or lane lines in the answer: the turn read outside writing (no user-fact candidate, outside rank).
                if found.contains(where: \.outside) { center.noteOutsideInput(for: context.room) }
                return Self.ok(found.isEmpty ? "(nothing)" : found.map(\.line).joined(separator: "\n"))
            case "assistant_settings_get":
                let keys = (arguments["keys"] as? [Any])?.compactMap { $0 as? String }
                let rows = Thread.isMainThread ? center.settingsList(keys) : DispatchQueue.main.sync { center.settingsList(keys) }
                return Self.ok(Self.json(rows))
            case "assistant_settings_set":
                guard AssistantPolicy.allows(name, profile: profile) else { return Self.failure("Settings cannot change in this turn.") }
                let changes = (arguments["changes"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
                guard !changes.isEmpty else { return Self.failure("changes: [{key, value, expect}]") }
                let why = arguments["why"] as? String ?? ""
                let lines = Thread.isMainThread ? center.requestSettings(room: context.room, changes: changes, why: why)
                    : DispatchQueue.main.sync { center.requestSettings(room: context.room, changes: changes, why: why) }
                return Self.ok(lines.joined(separator: "\n"))
            case "assistant_day_summary":
                let summary = (arguments["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !summary.isEmpty else { return Self.failure("summary is required.") }
                store.setDaySummary(String(summary.prefix(3000)), for: now)
                return Self.ok("Saved.")
            default:
                return Self.failure("Unknown tool " + name)
            }
        } catch AssistantFailure.failed(let why) {
            return Self.failure(why)
        } catch {
            return Self.failure(error.localizedDescription)
        }
    }

    private func proposeRoutine(_ arguments: [String: Any], center: AssistantCenter, tainted: Bool, now: Date) -> [String: Any] {
        func field(_ name: String, limit: Int) -> String {
            String((arguments[name] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
        }
        let title = field("title", limit: 160)
        guard !title.isEmpty, !Self.looksSecret(title) else { return Self.failure("Supply a short title.") }
        let kind = field("kind", limit: 20), settings = center.store.settings
        var action: [String: String]
        let mode: AssistantPlan.Mode
        if kind == "calendar" {
            let pattern = #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$"#
            let start = field("start", limit: 16), end = field("end", limit: 16)
            guard let calendar = settings.calendarName, !calendar.isEmpty else { return Self.failure("Set the assistant's personal calendar in Settings first.") }
            guard start.range(of: pattern, options: .regularExpression) != nil, end.range(of: pattern, options: .regularExpression) != nil,
                  let from = Self.date(start), let to = Self.date(end), from >= now,
                  (30 * 60...60 * 60).contains(Int(to.timeIntervalSince(from))) else {
                return Self.failure("Give a future 30–60 minute block using local YYYY-MM-DDTHH:mm.")
            }
            action = ["Calendar": calendar, "Start": start, "End": end]
            mode = .calendar
        } else if kind == "meetingNotes" || kind == "notionTodo" {
            let meeting = kind == "meetingNotes"
            let source = meeting ? settings.meetingNotesSource : settings.todoSource
            let key = meeting ? settings.meetingNotesTitle : settings.todoTitle
            guard let source, let id = UUID(uuidString: source), let key, !key.isEmpty else {
                return Self.failure("Set the target Notion data source ID and title property in Settings first.")
            }
            let body = field("content", limit: 4000)
            guard !body.isEmpty, !Self.looksSecret(body) else { return Self.failure("Supply content without passwords or keys.") }
            action = ["Data source": id.uuidString, "Title property": key, "Content": body, "Target": meeting ? "Meeting Notes" : "To Do"]
            mode = .notion
        } else { return Self.failure("Choose calendar, meetingNotes or notionTodo.") }
        let goal = mode == .calendar ? "[AI Illuminati] " + title : title
        let result = mode == .calendar ? L("개인 일정 블록 하나 추가", "Add one personal work block") : L("Notion 페이지 하나 추가", "Create one Notion page")
        var plan = AssistantPlan(id: UUID(), created: now, goal: goal, done: result,
                                 mode: mode, action: action, why: "Assistant routine", tainted: tainted)
        plan.hash = plan.fingerprint
        guard center.propose(plan) else { return Self.failure("The plan could not be saved.") }
        return Self.ok("Proposed. The user must approve the exact change before it is applied.")
    }

    // The sentences of the user's message that `quote` repeats or is part of (spacing and case ignored): a candidate's
    // evidence holds only the user's words (memory review A7). Empty when nothing matches, the quote is shorter than
    // quoteMinimum, or the turn has no user message: never the whole message (a pasted mail body is not the user's word).
    static let quoteMinimum = 8
    static func plain(_ s: String) -> String { s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    static func userWords(_ quote: String, from message: String, limit: Int = 400) -> String {
        let sentences = message.components(separatedBy: .newlines).flatMap { line in
            line.replacingOccurrences(of: #"([.!?。])\s+"#, with: "$1\n", options: .regularExpression).components(separatedBy: "\n")
        }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let q = plain(quote)
        guard q.count >= quoteMinimum else { return "" }
        let verbatim = plain(message).contains(q)
        let matched = sentences.filter {
            let p = plain($0)
            return p.contains(q) || (q.contains(p) && (verbatim || p.count >= quoteMinimum))
        }
        let out = String(matched.joined(separator: " ").prefix(limit))
        return plain(out).count >= quoteMinimum ? out : ""
    }

    // Keys and passwords stay out of the assistant's files (the user's memory has the same check, Memory.looksSecret).
    static func looksSecret(_ text: String) -> Bool {
        let lower = text.lowercased()
        if ["password", "passwd", "비밀번호", "api key", "api_key", "secret key", "private key", "-----begin"].contains(where: lower.contains) { return true }
        return text.range(of: #"(sk-[A-Za-z0-9_-]{16,}|ghp_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|xox[bp]-[A-Za-z0-9-]{10,})"#, options: .regularExpression) != nil
    }
}
