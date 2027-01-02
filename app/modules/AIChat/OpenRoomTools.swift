import Foundation
import AIAccounts
import AIChatRecords
import AIRuntime
import AIWorkspace
import AIProjects

// The tools of blank rooms (docs/OPEN_ROOM_PLAN.md). The coordinator chat, while it answers: who can work, the rooms, orders
// and reading what came of them (offered alongside its regular project/MCP tools). An agent, while it works on an order: read
// and post in its room and push. The switch off, or any other chat: none.
public final class OpenRoomTools: ToolProvider {
    public static let shared = OpenRoomTools()
    weak var host: Discussion?
    public var active: Bool { CoordinatorCenter.openRooms || !SeatRuns.shared.isEmpty }
    public func tools() -> [[String: Any]] { [] }
    static let lead: Set<String> = ["reply_to", "agents", "rooms", "room_open", "order", "order_tell", "order_stop", "room_read", "room_diff", "copy_retry", "plan_write", "mistake_note"]
    static let agent: Set<String> = ["room_read", "room_post", "push"]
    static let limit = 20_000

    private func main<T>(_ work: () throws -> T) rethrows -> T { Thread.isMainThread ? try work() : try DispatchQueue.main.sync(execute: work) }

    // The coordinator chat answering this very message.
    private func leads(_ context: ToolContext) -> Bool {
        guard CoordinatorCenter.openRooms, context.origin == .member, let turn = context.turn else { return false }
        return main {
            guard let host, let chat = host.conversations.first(where: { $0.id == context.room }), chat.coordinatorOf != nil,
                  !host.stoppingRooms.contains(chat.id), let last = chat.turns.last else { return false }
            return last.id == turn && last.answeredAt == nil
        }
    }
    // The agent working on its order now.
    private func seat(_ context: ToolContext) -> SeatRuns.Run? {
        guard context.origin == .member, let run = SeatRuns.shared.run(seat: context.room), ProjectWork.run(for: context) != nil else { return nil }
        return run
    }

    public func tools(context: ToolContext) -> [[String: Any]] {
        let string: [String: Any] = ["type": "string"], strings: [String: Any] = ["type": "array", "items": string]
        let number: [String: Any] = ["type": "integer"], numbers: [String: Any] = ["type": "array", "items": number]
        func tool(_ name: String, _ description: String, _ props: [String: Any] = [:], _ required: [String] = []) -> [String: Any] {
            ["name": name, "description": description, "inputSchema": ["type": "object", "properties": props, "required": required, "additionalProperties": false]]
        }
        if leads(context) {
            main { host?.openRooms.trace(context.room, "blank room tools listed") }
            return [
                tool("reply_to", "Select the supplied user question IDs this answer addresses. Empty suppresses automatic quotes.", ["question_ids": strings], ["question_ids"]),
                tool("agents", "The AIs you can order: usage left, their models, what they work on now, and which ones the automatic pick may take."),
                tool("rooms", "Your blank rooms: subject, who worked there, the last answer, whether someone works now."),
                tool("room_open", "Open a new blank room.", ["title": string], ["title"]),
                tool("order", "Give an order in a room. Only text is needed (and a room, or new_room with a title). The agents answer in the room; you are woken as each order ends (orders finishing within a few seconds are grouped).",
                     ["room": ["type": "string", "description": "R1, R2, …"], "new_room": ["type": "string", "description": "A title: opens this room and gives the order there"],
                      "text": ["type": "string", "description": "What to do, how far to go and what to answer. The agent never saw this chat."],
                      "to": ["type": "array", "items": string, "description": "Who, by name (an AI, its kind or a model) or \"auto\"; one entry per agent. Left out: one, picked by usage"],
                      "origin_questions": strings,
                      "tier": ["type": "string", "enum": OrderTier.allCases.map(\.label), "description": "T2 by default. T1: a set command, copy or plain push. T3: design across modules, a bug of unknown cause, an important plan. T4: only after T3 failed twice on a severe problem, or when the user asked"],
                      "tier_reason": ["type": "string", "description": "Why T3 or T4 is needed; without it T3/T4 runs as T2"],
                      "kind": ["type": "string", "enum": RoomOrder.Kind.allCases.filter { $0 != .correction }.map(\.rawValue)],
                      "source_order": ["type": "integer", "description": "Original work order number for review, merge, ship or push"],
                      "except": ["type": "array", "items": string, "description": "AIs an automatic pick leaves out"],
                      "model": ["type": "string", "description": "A model id from agents, for the AIs named in to"], "effort": string,
                      "where": ["type": "string", "description": "main (default): the project's main folder. copy: a new copy (work tree) for each agent. own: the copy that agent already has in this room. #N: the folder order N's agent worked in"],
                      "see": ["type": "string", "description": "all (default): the room's posts. order: only this order, not the room. Or post numbers, e.g. \"3,7\""],
                      "rounds": ["type": "integer", "description": "How many times they answer each other (default 1). It ends early when nobody has more to add"],
                      "after": ["type": "array", "items": number, "description": "Orders that must end first. If one failed, this does not start"],
                      "urgent": ["type": "boolean", "description": "With one after order whose copy is in a batch already being tested: start now on that batch's temporary copy instead of waiting for it to merge. The card stays for the user if that batch fails or leaves the after order out"]], ["text"]),
                tool("order_tell", "Say something to the agents of a running order without stopping them.", ["order": number, "text": string], ["order", "text"]),
                tool("order_stop", "Stop an order. What its agents changed so far stays in the folder; say in the next order (after: [this one]) whether to keep or undo it.", ["order": number], ["order"]),
                tool("room_read", "Read posts of a room: the newest, by number, or those containing a text.", ["room": string, "posts": numbers, "query": string, "last": number], ["room"]),
                tool("room_diff", "What an order changed, from Git: its folder's HEAD when it started against the folder now, uncommitted changes too. Others who worked in the same folder are in it as well. mode: diff (default), stat, log. Cut at \(Self.limit) characters.",
                     ["order": number, "mode": ["type": "string", "enum": ["diff", "stat", "log"]], "paths": strings], ["order"]),
                tool("copy_retry", "Have the app run its automatic merge again for the copy an order worked in: the latest main into the copy, the project's full test from the start, then the merge into main when it passes. The app merges, never an AI. Use it after the fix for a reason an AI can fix (main's own changes, a fix the app did not send back), or when a result says the merge was cut. You hear how it went with that copy's last order.",
                     ["order": number], ["order"]),
                tool("plan_write", "Your plan for large work (goal, parts, what is done): the pinned note \"계획\" of this chat, which the user reads, edits and can undo. Replaces its text; you get it in every turn.", ["text": string], ["text"]),
                tool("mistake_note", "One line about something that went wrong because of an order, so it is not repeated.", ["text": string], ["text"]),
            ]
        }
        if let run = seat(context) {
            let read = run.see == .order ? [] : [tool("room_read", "Read posts of this room: the newest, by number, or those containing a text.", ["posts": numbers, "query": string, "last": number])]
            return read + [
                tool("room_post", "Post something in the room while you still work, only when others need it now. Your answer is posted by itself.", ["text": string], ["text"]),
                tool("push", "Only when your order says to push: push the branch checked out in the project's main folder as it is. Never stable, never force."),
            ]
        }
        return []
    }

    static func reply(_ text: String) -> [String: Any] { ["content": [["type": "text", "text": text]], "isError": false] }
    static func failure(_ text: String) -> [String: Any] { ["content": [["type": "text", "text": text]], "isError": true] }
    private static func text(_ arguments: [String: Any], _ key: String) -> String { (arguments[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func int(_ value: Any?) -> Int? { value as? Int ?? (value as? Double).map(Int.init) ?? (value as? String).flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "# "))) } }
    private static func ints(_ value: Any?) -> [Int] { (value as? [Any])?.compactMap(int) ?? int(value).map { [$0] } ?? [] }
    private static func list(_ value: Any?) -> [String] { ((value as? [Any])?.compactMap { $0 as? String } ?? (value as? String).map { [$0] } ?? []).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }

    public func call(_ name: String, _ arguments: [String: Any], context: ToolContext) -> [String: Any] {
        do {
            if Self.lead.contains(name), leads(context) {
                do {
                    let text = try coordinate(name, arguments, context)
                    main { host?.openRooms.trace(context.room, name + " → ok") }
                    return Self.reply(text)
                } catch {
                    main { host?.openRooms.trace(context.room, name + " → " + OpenRoomBrief.line(error.localizedDescription, 160)) }
                    throw error
                }
            }
            if Self.agent.contains(name), let run = seat(context) { return Self.reply(try work(name, arguments, context, run)) }
            return Self.failure("\(name) works only in a coordinator chat or a blank room's agent while it answers.")
        } catch { return Self.failure(error.localizedDescription) }
    }

    private func coordinate(_ name: String, _ arguments: [String: Any], _ context: ToolContext) throws -> String {
        let chat = context.room
        if name == "room_diff" { return try diff(arguments, chat) }   // Git, off the main thread
        return try main {
            guard let host, let store = host.openRooms.store(coordinator: chat) else { throw MaterialReader.error("The chats are not ready.") }
            let rooms = host.openRooms
            // 1 is today's #1; a full id (another day's, in the brief) is that order. Unknown numbers stay for the error.
            func resolve(_ n: Int?) -> Int? { n.map { OpenRooms.resolveOrderID($0, in: store.book) ?? $0 } }
            func room(_ key: String) throws -> Conversation {
                guard let found = rooms.room(key, coordinator: chat) else {
                    throw MaterialReader.error("No room \"\(key)\". Rooms: " + (rooms.rooms(chat).map(OpenRooms.name).joined(separator: ", ")) + ".")
                }
                return found
            }
            guard leads(context), let current = host.conversation(chat).turns.last else { throw MaterialReader.error("Turn ended.") }
            func selected(_ key: String) throws -> [UUID] {
                let allowed = Set(current.origins + (current.isWake ? [] : [current.id]))
                guard let raw = arguments[key] as? [String], raw.count <= allowed.count else { throw MaterialReader.error("Expected question IDs from this turn.") }
                let ids = raw.compactMap(UUID.init(uuidString:))
                guard Set(ids).count == raw.count, ids.allSatisfy({ id in
                    allowed.contains(id) && host.conversation(chat).turns.contains { $0.id == id && !$0.isWake }
                }) else { throw MaterialReader.error("Unknown or duplicate question ID.") }
                return ids
            }
            switch name {
            case "reply_to":
                let ids = try selected("question_ids")
                host.changeTurn(chat, host.conversation(chat).turns.count - 1, save: true) { $0.answerReplyTo = ids }
                return "Saved."
            case "agents": return agents(host, chat, store.book)
            case "rooms":
                let list = rooms.rooms(chat).map(rooms.roomLine)
                return list.isEmpty ? "No rooms yet." : list.joined(separator: "\n")
            case "room_open": return "Opened " + OpenRooms.name(host.conversation(try rooms.openRoom(coordinator: chat, title: Self.text(arguments, "title")))) + "."
            case "order":
                var ask = OpenRooms.Ask()
                if let raw = arguments["tier"] {
                    guard let tier = OrderTier.parse(String(describing: raw)) else { throw MaterialReader.error("tier must be T1–T4.") }
                    ask.tier = tier
                }
                ask.tierReason = Self.text(arguments, "tier_reason").isEmpty ? nil : Self.text(arguments, "tier_reason")
                if arguments["kind"] != nil {
                    guard let kind = RoomOrder.Kind(rawValue: Self.text(arguments, "kind")), kind != .correction else { throw MaterialReader.error("Unknown order kind.") }
                    ask.kind = kind
                }
                ask.sourceOrder = resolve(Self.int(arguments["source_order"]))
                if arguments["source_order"] != nil, ask.sourceOrder.flatMap({ store.book.order($0) })?.coordinator != chat {
                    throw MaterialReader.error("Unknown source order.")
                }
                if arguments["origin_questions"] != nil { ask.originRefs = try selected("origin_questions") }
                ask.text = Self.text(arguments, "text"); ask.to = Self.list(arguments["to"]); ask.except = Self.list(arguments["except"])
                ask.model = Self.text(arguments, "model").isEmpty ? nil : Self.text(arguments, "model")
                ask.effort = Self.text(arguments, "effort").isEmpty ? nil : Self.text(arguments, "effort")
                ask.rounds = Self.int(arguments["rounds"]) ?? 1; ask.after = Self.ints(arguments["after"]).compactMap(resolve)
                ask.urgent = arguments["urgent"] as? Bool == true
                switch Self.text(arguments, "where").lowercased() {
                case "", "main": ask.place = .main
                case "copy": ask.place = .copy
                case "own": ask.place = .own
                case let other:
                    guard let n = Self.int(other) else { throw MaterialReader.error("where is main, copy, own or #N.") }
                    ask.place = .of(resolve(n) ?? n)
                }
                switch Self.text(arguments, "see").lowercased() {
                case "", "all": ask.see = arguments["see"] is [Any] ? .posts(Self.ints(arguments["see"])) : .all
                case "order": ask.see = .order
                case let other:
                    let ids = other.split(whereSeparator: { ", ".contains($0) }).compactMap { Self.int(String($0)) }
                    guard !ids.isEmpty else { throw MaterialReader.error("see is all, order or post numbers.") }
                    ask.see = .posts(ids)
                }
                // Everything about the order is understood before a new room is opened for it.
                guard !ask.text.isEmpty else { throw MaterialReader.error("An order needs a text.") }
                for who in ask.to + ask.except { _ = try rooms.slot(who, coordinator: chat) }
                let new = Self.text(arguments, "new_room"), key = Self.text(arguments, "room")
                guard !new.isEmpty || !key.isEmpty else { throw MaterialReader.error("Give a room (R1, …) or new_room with a title.") }
                let id = new.isEmpty ? try room(key).id : try rooms.openRoom(coordinator: chat, title: new)
                let order = try rooms.order(ask, room: id, coordinator: chat, batch: context.turn)
                let who = order.runs.map { $0.name + ($0.error.map { ": " + $0 } ?? "") }.joined(separator: ", ")
                var lowered = ""
                if let asked = ask.tier, asked >= .hard, ask.tierReason == nil, let ran = order.tier, ran < asked {
                    lowered = " \(asked.label) had no tier_reason: it runs as \(ran.label)."
                }
                return "Order \(order.displayTag()) in \(OpenRooms.name(host.conversation(id))): \(order.state.rawValue)\(who.isEmpty ? "" : " (" + who + ")"). Send other orders now, or end this answer at once; you are woken as each order ends." + lowered
            case "order_tell":
                guard let id = resolve(Self.int(arguments["order"])), !Self.text(arguments, "text").isEmpty else { throw MaterialReader.error("Give the order's number and a text.") }
                return try rooms.tell(id, Self.text(arguments, "text"), coordinator: chat)
            case "order_stop":
                guard let id = resolve(Self.int(arguments["order"])) else { throw MaterialReader.error("Give the order's number.") }
                try rooms.stop(id, coordinator: chat)
                return "Order \(RoomOrder.tag(id)) is stopping. Its edits so far stay in the folder. An order with after: [\(RoomOrder.toolNumber(id))] starts once it has stopped."
            case "copy_retry":
                guard let id = resolve(Self.int(arguments["order"])), store.book.order(id)?.coordinator == chat else { throw MaterialReader.error("Give the number of one of your orders.") }
                if let why = rooms.merges.retry(store, id) { throw MaterialReader.error(why) }
                return "The copy of order \(RoomOrder.tag(id)) is in line: the app takes the latest main in, runs the full test and merges it when it passes. You are woken with the result."
            case "room_read": return Self.read(OpenRooms.log(try room(Self.text(arguments, "room")).id).posts, arguments)
            case "plan_write":
                // The plan is a note the user sees (ChatNoteTools.writePlan); rooms.json keeps a copy for a later coordinator chat.
                let plan = Self.text(arguments, "text")
                if !plan.isEmpty || NoteStore.load(chat)?.plan != nil { try ChatNoteTools.shared.writePlan(plan, context: context) }
                try store.update { $0.plan = plan }
                return "Saved in the pinned plan note the user sees."
            default:
                guard !Self.text(arguments, "text").isEmpty else { throw MaterialReader.error("Give one line.") }
                try store.noteMistake(Self.text(arguments, "text"))
                return "Noted."
            }
        }
    }

    private func agents(_ host: Discussion, _ chat: UUID, _ book: OrderBook) -> String {
        let off = ChatPicks.autoOff(host.model), credits = OrderModelAccess.blocked()
        let lines = host.openRooms.agents(chat).map { account -> String in
            let busy = book.orders.filter { $0.runs.contains { $0.account == account.id && $0.state == .running } }.map { $0.displayTag() }
            let models = ChatModelChoices.listed(account).map(\.id)
            let usage = host.model.latestUsage[account.id].map { "\(Int(min($0.leftNow ?? 100, 100)))% left (\(AutoPick.usageLine($0)))" } ?? "usage not read"
            return "- \(host.label(account)) (\(account.provider.title)): \(usage)"
                + (credits.contains(account.id) ? "; out of credits for now (named: another stands in)" : off.contains(account.id) ? "; only when named" : "") + (busy.isEmpty ? "" : "; working on " + busy.joined(separator: ", "))
                + (models.isEmpty ? "" : "; models: " + models.joined(separator: ", "))
        }
        return lines.isEmpty ? "No AI is signed in for this chat." : lines.joined(separator: "\n")
    }

    static func read(_ all: [RoomPost], _ arguments: [String: Any]) -> String {
        let ids = ints(arguments["posts"]), query = text(arguments, "query"), last = max(1, int(arguments["last"]) ?? 10)
        let found = !ids.isEmpty ? all.filter { ids.contains($0.id) }
            : Array((query.isEmpty ? all : all.filter { $0.text.localizedCaseInsensitiveContains(query) || $0.by.localizedCaseInsensitiveContains(query) }).suffix(last))
        guard !found.isEmpty else { return "No such posts (\(all.count) in the room)." }
        let whole = found.map { OpenRoomBrief.post($0, limit) }.joined(separator: "\n\n")
        return whole.count > limit * 2 ? String(whole.prefix(limit * 2)) + "\n… (cut; ask for fewer posts)" : whole
    }

    private func diff(_ arguments: [String: Any], _ chat: UUID) throws -> String {
        guard let n = Self.int(arguments["order"]), let order = main({ () -> RoomOrder? in
            guard let book = host?.openRooms.store(coordinator: chat)?.book else { return nil }
            return OpenRooms.resolveOrderID(n, in: book).flatMap(book.order)
        }) else { throw MaterialReader.error("No such order.") }
        let paths = Self.list(arguments["paths"]), mode = Self.text(arguments, "mode")
        guard paths.allSatisfy({ !$0.hasPrefix("-") && !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") }) else { throw MaterialReader.error("Paths are relative to the project, inside it.") }
        var parts: [String] = []
        for run in order.runs {
            guard let base = run.base, let root = run.root else { parts.append("\(run.name): never started."); continue }
            let out: String
            if mode == "log" {
                out = try ProjectProcess.git(["log", "--oneline", "--no-color", base + "..HEAD", "--"] + paths, root: root)
            } else {
                let diff = try ReviewDiff.load(.orderRun(base: base), root: root, paths: paths)
                out = mode == "stat" ? diff.stat : diff.patch(limit: Self.limit)
            }
            parts.append("\(run.name) in \(run.branch.map { "copy \($0)" } ?? "the main folder") since \(base.prefix(9)):\n"
                         + (out.isEmpty ? "(no changes)" : out))
        }
        let text = parts.joined(separator: "\n\n")
        return text.count > Self.limit ? String(text.prefix(Self.limit)) + "\n… (cut; give paths to see the rest)" : text
    }

    private func work(_ name: String, _ arguments: [String: Any], _ context: ToolContext, _ run: SeatRuns.Run) throws -> String {
        guard let live = ProjectWork.run(for: context) else { throw MaterialReader.error("This answer has ended.") }
        switch name {
        case "room_read":
            let posts = OpenRooms.log(run.room).posts
            switch run.see {
            case .order: throw MaterialReader.error("This order is answered without reading the room.")
            case .posts(let ids): return Self.read(posts.filter { ids.contains($0.id) }, arguments)
            case .all: return Self.read(posts, arguments)
            }
        case "room_post":
            let text = Self.text(arguments, "text")
            guard !text.isEmpty else { throw MaterialReader.error("Give a text.") }
            let by = main { context.asker.flatMap { host?.label($0) } } ?? "AI"
            let post = try OpenRooms.log(run.room).add(RoomPost(kind: .note, by: by, account: context.asker?.id, text: text, order: run.order, seat: context.room))
            main { host?.openRooms.noted(run.room) }
            return "Posted as #\(post.id)."
        case "push":
            guard let project = main({ () -> ProjectBinding? in
                guard let host, let room = host.conversations.first(where: { $0.id == run.room })?.openRoom else { return nil }
                return host.openRooms.project(coordinator: room.coordinator)
            }) else { throw MaterialReader.error("The room is gone.") }
            try main {
                guard let rooms = host?.openRooms else { throw MaterialReader.error("The room is gone.") }
                try rooms.markPush(run)
            }
            let pushed = try GitLink.pushCurrent(project, token: live.attempt)
            DispatchQueue.main.async { NotificationCenter.default.post(name: .projectPushed, object: nil, userInfo: ["project": project]) }
            return "Pushed \(pushed.branch) at \(pushed.sha)."
        default: throw MaterialReader.error("Unknown tool: " + name)   // merge and discard are the user's card buttons only
        }
    }
}
