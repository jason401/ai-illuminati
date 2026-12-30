import Foundation
import AIAccounts
import AIWorkspace

// todo_add: from any chat (a project's or not, a TODO's own one too), the AI writes a TODO on a project's board
// when the user asks, e.g. an idea from another talk. Always a draft: nothing runs until the user presses Start.
// todo_list / todo_edit: the same chats read a board in its order and, when the user asks, change any TODO that is
// not running: a draft's or ready one's text, draft ↔ ready (ready runs without ▶ Start), and the place of any;
// and mark any TODO done (a running one's chat is stopped, unless it is the asking chat: its answer just ends) or cancel
// any that is not running or finished. None of it waits for the project's lock: the board is the app's data, not the work tree.
// An Enterprise chat sees and writes only its organization's projects; any other chat only projects without a lock.
public final class TodoAddLink: ToolProvider {
    public static let shared = TodoAddLink()
    var store: () -> TodoStore = { TodoStore.shared }
    var names: () -> [String: String] = { ProjectInfoStore.shared.names }
    var stopChat: (UUID) -> Void = { room in TodoScheduler.shared?.chats.stop(room) }   // a running TODO marked done from another chat (main thread)
    public var active: Bool { true }
    public func tools() -> [[String: Any]] { [] }
    private func main<T>(_ work: () -> T) -> T { Thread.isMainThread ? work() : DispatchQueue.main.sync(execute: work) }

    // The TODOs each chat's newest answer added or changed, so the chat does not offer to add its answer once more
    // (the busy card, BusyPlanRun in AIChat). Kept in memory for the open answer only: a newer turn replaces the chat's entry.
    private var writes: [UUID: (turn: UUID, ids: [UUID])] = [:]
    private let writesLock = NSLock()
    private func wrote(_ id: UUID, _ context: ToolContext) {
        guard let turn = context.turn else { return }
        writesLock.lock(); defer { writesLock.unlock() }
        var entry = writes[context.room].flatMap { $0.turn == turn ? $0 : nil } ?? (turn: turn, ids: [])
        if !entry.ids.contains(id) { entry.ids.append(id) }
        writes[context.room] = entry
    }
    public func written(room: UUID, turn: UUID) -> [UUID] {
        writesLock.lock(); defer { writesLock.unlock() }
        return writes[room].flatMap { $0.turn == turn ? $0.ids : nil } ?? []
    }

    // The asking chat while its newest message is being answered (a session of an earlier answer adds nothing), and the projects it may write to.
    private func scope(_ context: ToolContext) -> (chat: ProjectChatSummary, projects: [TodoProject])? {
        guard context.asker != nil, let turn = context.turn else { return nil }
        let (chats, names) = main { (ProjectChats.list(), self.names()) }
        guard let chat = chats.first(where: { $0.id == context.room }), chat.openTurn == turn else { return nil }
        let mine = chat.lock?.organization
        let projects = TodoProject.all(store().current, chats: chats, names: names).filter { $0.lock?.organization == mine }
        return (chat, projects)
    }

    private static func describe(_ projects: [TodoProject]) -> String {
        projects.prefix(30).map { "\($0.name) (\($0.binding.isFolderless ? "no folder" : $0.binding.root))" }.joined(separator: "; ")
    }

    public func tools(context: ToolContext) -> [[String: Any]] {
        guard let (chat, projects) = scope(context), !projects.isEmpty else { return [] }
        let string: [String: Any] = ["type": "string"]
        let here = chat.project.flatMap { p in projects.first { $0.binding.root == p.root && $0.binding.groupKey == p.groupKey } }
        let localOK: [String: Any] = ["type": "boolean", "description": "local-ok: a model on this Mac with hands may do it (a cloud AI then reviews and commits). Only when the user asks; for small, clear changes."]
        return [["name": "todo_add",
                 "description": "Add a TODO to the user's TODO board for a project, from any chat, when the user asks to add or note one (or clearly agrees to your suggestion). Never on your own. It is added as a draft: it runs only when the user presses Start on the board. title: one short line in the user's language; detail: write it so an AI that never saw this chat can start at once (no \"as discussed\"): the goal or problem and why; the steps; done when (how to check). When relevant, add: the files or places involved, what you checked versus guessed, and what not to touch. Before adding, check todo_list; if a TODO already covers it, offer to merge with todo_edit instead. after: ids from todo_list of TODOs on the same board that must finish first, only when order matters. project: a name or folder from the list\(here.map { "; leave it out for this chat's project \($0.name)" } ?? ""). One TODO per call. Projects: " + Self.describe(projects),
                 "inputSchema": ["type": "object", "properties": ["title": string, "detail": string, "project": string, "ask_first": ["type": "boolean"], "local_ok": localOK, "after": ["type": "array", "items": string]],
                                 "required": ["title"], "additionalProperties": false]],
                ["name": "todo_list",
                 "description": "List the TODOs on a project's board in the board's order (the ready ones run top to bottom; drafts are skipped until made ready) with their position, id, state (draft, ready, running, review = waits for the user's check, needsYou = waits for the user's answer, needsYou (parked) = waits for the user's answer while the TODOs below go on, done, cancelled), title, ask_first and full detail, before todo_edit, 30 at a time (offset: how many to skip, for the next ones). Done and cancelled ones only with include_done. project: as for todo_add\(here.map { "; leave it out for this chat's project \($0.name)" } ?? "; leave it out for every project")).",
                 "inputSchema": ["type": "object", "properties": ["project": string, "offset": ["type": "integer"], "include_done": ["type": "boolean"]], "additionalProperties": false]],
                ["name": "todo_edit",
                 "description": "Change a TODO (from todo_list) only when the user asks. Never on your own: a TODO made ready runs without the user pressing Start. id: its id from todo_list. Give only what changes: title (one short line), detail (replaces the whole detail: when changing it, keep its parts (goal, steps, done when) and every requirement that still holds), ask_first, state (\"draft\" or \"ready\"; \"done\" only when the user asks to mark it done or finished, alone; \"cancelled\" only when the user asks to remove or cancel it, alone), before (the id of a TODO of the same board to put it in front of, or \"end\"). state \"done\" works from any state: a running TODO's work stops (in its own chat this answer may finish), and the TODOs after it go on. state \"cancelled\" works on any TODO that is not running or done. Otherwise a running TODO cannot be changed at all; title, detail, ask_first and draft/ready only for draft or ready ones; any other (review, needsYou, done, cancelled) can only move with before.",
                 "inputSchema": ["type": "object", "properties": ["id": string, "title": string, "detail": string, "ask_first": ["type": "boolean"], "local_ok": localOK,
                                                                   "state": ["type": "string", "enum": ["draft", "ready", "done", "cancelled"]], "before": string],
                                 "required": ["id"], "additionalProperties": false]]]
    }

    // The TODOs this chat may see, in board order with their place in their list: in lists of its projects (one project when given).
    private func visible(_ projects: [TodoProject], in data: TodoData) -> [(project: TodoProject, place: Int, item: TodoItem)] {
        data.lists.flatMap { list -> [(project: TodoProject, place: Int, item: TodoItem)] in
            guard let lp = list.project, let p = projects.first(where: { $0.binding.root == lp.root && $0.binding.groupKey == lp.groupKey }) else { return [] }
            return data.ordered(list.id).enumerated().map { (p, $0.offset + 1, $0.element) }
        }
    }

    // A name (any case), a folder path, or a folder name; nil with the reason when none or several fit.
    static func pick(_ wanted: String, in projects: [TodoProject]) -> (TodoProject?, String?) {
        let w = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = (w as NSString).expandingTildeInPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let tests: [(TodoProject) -> Bool] = [
            { $0.name.caseInsensitiveCompare(w) == .orderedSame },
            { !$0.binding.isFolderless && $0.binding.root.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == path },
            { !$0.binding.isFolderless && ($0.binding.root as NSString).lastPathComponent.caseInsensitiveCompare(w) == .orderedSame }]
        for test in tests {
            let found = projects.filter(test)
            if found.count == 1 { return (found[0], nil) }
            if found.count > 1 { return (nil, "Several projects fit \"\(w)\": " + describe(found) + ". Give the folder path.") }
        }
        return (nil, "No project \"\(w)\". Projects: " + describe(projects) + ".")
    }

    private static func reply(_ text: String) -> [String: Any] { ["content": [["type": "text", "text": text]], "isError": false] }

    public func call(_ name: String, _ arguments: [String: Any], context: ToolContext) -> [String: Any] {
        guard ["todo_add", "todo_list", "todo_edit"].contains(name) else { return ProjectTools.failure("Unknown tool: " + name) }
        guard let (chat, projects) = scope(context), !projects.isEmpty else { return ProjectTools.failure("TODO tools are not available for this answer.") }
        func text(_ key: String) -> String { (arguments[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func oneLine(_ value: String) -> String { String(value.split(whereSeparator: \.isNewline).first.map(String.init)?.prefix(200) ?? "") }
        let store = store()
        if name == "todo_list" {
            var shown = projects
            if !text("project").isEmpty {
                let (found, why) = Self.pick(text("project"), in: projects)
                guard let found else { return ProjectTools.failure(why ?? "No such project.") }
                shown = [found]
            } else if let p = chat.project, let found = projects.first(where: { $0.binding.root == p.root && $0.binding.groupKey == p.groupKey }) { shown = [found] }
            let data = store.current
            let all = arguments["include_done"] as? Bool == true
            let list = visible(shown, in: data).filter { all || ($0.item.state != .done && $0.item.state != .cancelled) }
            guard !list.isEmpty else { return Self.reply("No\(all ? "" : " open") TODOs on " + shown.map(\.name).joined(separator: ", ") + ".") }
            let skip = min(max(arguments["offset"] as? Int ?? 0, 0), list.count)
            let page = list.dropFirst(skip).prefix(30)
            guard !page.isEmpty else { return Self.reply("No TODOs after offset \(skip): there are \(list.count).") }
            let lines = page.map { p, place, item in
                let mode = data.mode(item).rawValue
                return "id: \(item.id.uuidString)\nproject: \(p.name) (in order, mode \(mode))\nplace: \(place)\nstate: \(item.state.rawValue)\(item.isParked ? " (parked)" : "")\ntitle: \(item.title)\nask_first: \(item.askFirst)\(item.localOK ? "\nlocal_ok: true" : "")\(item.after.isEmpty ? "" : "\nafter: " + item.after.map(\.uuidString).joined(separator: ", "))\ndetail:\n\(item.detail.isEmpty ? "(none)" : item.detail)"
            }
            return Self.reply(lines.joined(separator: "\n\n---\n\n") + (skip + page.count < list.count ? "\n\n(\(list.count - skip - page.count) more: call again with offset \(skip + page.count).)" : ""))
        }
        if name == "todo_edit" {
            guard let id = UUID(uuidString: text("id")) else { return ProjectTools.failure("id is required: take it from todo_list.") }
            let data = store.current
            guard let found = visible(projects, in: data).first(where: { $0.item.id == id })?.item else { return ProjectTools.failure("No TODO with that id here: call todo_list.") }
            let title = arguments["title"] == nil ? nil : oneLine(text("title"))
            if title?.isEmpty == true { return ProjectTools.failure("title cannot be empty.") }
            // A detail longer than todo_add's limit (written on the board) may be sent back whole: nothing is cut.
            let detail = arguments["detail"] == nil ? nil : text("detail")
            let limit = max(8000, found.detail.count)
            if let detail, detail.count > limit { return ProjectTools.failure("detail is too long (\(detail.count) characters, at most \(limit)): shorten it; nothing was changed.") }
            let askFirst = arguments["ask_first"] as? Bool, localOK = arguments["local_ok"] as? Bool
            if text("state") == "done" {
                guard title == nil, detail == nil, askFirst == nil, localOK == nil, arguments["before"] == nil else {
                    return ProjectTools.failure("state \"done\" goes alone: give only id and state; nothing was changed.")
                }
                do {
                    // The TODO's own chat answers for it now: that answer just ends; another chat's work is stopped.
                    guard let old = try store.markDone(id, running: true, organization: .some(chat.lock?.organization)) else {
                        return Self.reply("\"\(found.title)\" is already done; nothing was changed. Tell the user.")
                    }
                    if old.state == .running, let room = old.room, room != chat.id { let stop = stopChat; main { stop(room) } }
                    wrote(id, context)
                    let stopped = old.state == .running ? (old.room == chat.id ? " Its attempt ends with this answer: do not call task_done or task_ask." : " Its running work was stopped.") : ""
                    return Self.reply("Marked \"\(old.title)\" done (it was \(old.state.rawValue)).\(stopped) The TODOs after it go on. Tell the user briefly.")
                } catch { return ProjectTools.failure(error.localizedDescription) }
            }
            if text("state") == "cancelled" {
                guard title == nil, detail == nil, askFirst == nil, localOK == nil, arguments["before"] == nil else {
                    return ProjectTools.failure("state \"cancelled\" goes alone: give only id and state; nothing was changed.")
                }
                do {
                    let was = try store.cancelForAI(id, organization: chat.lock?.organization)
                    if was == .cancelled { return Self.reply("\"\(found.title)\" is already cancelled; nothing was changed. Tell the user.") }
                    if was == .done { return ProjectTools.failure("\"\(found.title)\" is done: it cannot be cancelled. Nothing was changed. Tell the user.") }
                    wrote(id, context)
                    return Self.reply("Cancelled \"\(found.title)\" (it was \(was.rawValue)). It stays on the board under the cancelled ones. Tell the user briefly.")
                } catch TodoError.busy {
                    return ProjectTools.failure("That TODO is running: it cannot be cancelled now (only marked done). Nothing was changed. Tell the user.")
                } catch { return ProjectTools.failure(error.localizedDescription) }
            }
            var ready: Bool?
            if arguments["state"] != nil {
                guard ["draft", "ready"].contains(text("state")) else { return ProjectTools.failure("state must be \"draft\", \"ready\", \"done\" or \"cancelled\".") }
                ready = text("state") == "ready"
            }
            var before: UUID??
            if arguments["before"] != nil {
                if text("before").lowercased() == "end" { before = .some(nil) }
                else if let other = UUID(uuidString: text("before")), data.item(other)?.listID == found.listID { before = .some(other) }
                else { return ProjectTools.failure("before must be the id of a TODO on the same board (from todo_list) or \"end\"; nothing was changed.") }
            }
            guard title != nil || detail != nil || askFirst != nil || localOK != nil || ready != nil || before != nil else {
                return ProjectTools.failure("Nothing to change: give title, detail, ask_first, local_ok, state or before.")
            }
            if let localOK {
                guard [.draft, .ready].contains(found.state) else { return ProjectTools.failure("local_ok changes only on a draft or ready TODO; nothing was changed. Tell the user.") }
                let saved = (try? store.change(id) { $0.localOK = localOK }) != nil
                if title == nil && detail == nil && askFirst == nil && ready == nil && before == nil {
                    guard saved else { return ProjectTools.failure("local_ok could not be saved; nothing was changed. Tell the user.") }
                    wrote(id, context)
                    return Self.reply("\"\(found.title)\" is \(localOK ? "now local-ok: a model on this Mac with hands may do it" : "no longer local-ok"). Tell the user briefly.")
                }
            }
            do {
                let item = try store.editForAI(id, title: title, detail: detail, askFirst: askFirst, ready: ready, before: before, organization: chat.lock?.organization)
                wrote(id, context)
                let note = item.state == .ready ? " It is ready: it may start by itself when its turn comes." : item.state == .draft ? " It is a draft: it runs only when the user presses Start or makes it ready." : ""
                return Self.reply("Changed \"\(item.title)\" (\(item.state.rawValue)).\(note) Tell the user briefly.")
            } catch TodoError.busy {
                return ProjectTools.failure("That TODO is running: it cannot be changed or moved now. Tell the user.")
            } catch TodoError.notEditable {
                return ProjectTools.failure("That TODO is \(store.current.item(id)?.state.rawValue ?? found.state.rawValue): only its place can change (before). Nothing was changed. Tell the user.")
            } catch { return ProjectTools.failure(error.localizedDescription) }
        }
        let title = oneLine(text("title"))
        guard !title.isEmpty else { return ProjectTools.failure("title is required.") }
        let target: TodoProject
        if !text("project").isEmpty {
            let (found, why) = Self.pick(text("project"), in: projects)
            guard let found else { return ProjectTools.failure(why ?? "No such project.") }
            target = found
        } else if let p = chat.project, let found = projects.first(where: { $0.binding.root == p.root && $0.binding.groupKey == p.groupKey }) {
            target = found
        } else {
            return ProjectTools.failure("This chat is not linked to a project: ask the user which one, then give project. Projects: " + Self.describe(projects) + ".")
        }
        // The report card shows in the chat it came from, unless that is a TODO's own chat (it has its own card).
        let origin = store.current.items.contains { $0.room == chat.id } ? nil : chat.id
        // after: open TODOs of the board it goes to; any other id refuses the whole call (none is dropped silently).
        var after: [UUID] = []
        if let raw = arguments["after"] {
            let data = store.current
            let board = data.lists.first { $0.project?.root == target.binding.root && $0.project?.groupKey == target.binding.groupKey }?.id
            for value in raw as? [Any] ?? [raw] {
                let s = (value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard let id = UUID(uuidString: s), let other = data.item(id), other.listID == board, ![.done, .cancelled].contains(other.state) else {
                    return ProjectTools.failure("after: \"\(s)\" is not an open TODO on \(target.name)'s board (take ids from todo_list); nothing was added.")
                }
                if !after.contains(id) { after.append(id) }
            }
        }
        let before = Set(store.current.items.map(\.id))
        do {
            let item = try store.add(title: title, detail: String(text("detail").prefix(8000)), project: target.binding, projectName: target.name, after: after,
                                     askFirst: arguments["ask_first"] as? Bool ?? false, originRoom: origin, lock: target.lock, fromAI: true)
            if !before.contains(item.id), arguments["local_ok"] as? Bool == true { try? store.change(item.id) { $0.localOK = true } }
            if before.contains(item.id) {
                return ["content": [["type": "text", "text": "Already on \(target.name)'s board as \"\(item.title)\" (\(item.state.rawValue)); nothing was added or changed. Tell the user."]], "isError": false]
            }
            wrote(item.id, context)
            let titles = after.compactMap { store.current.item($0).map { "\"\($0.title)\"" } }
            let waits = titles.isEmpty ? "" : " It waits for " + titles.joined(separator: ", ") + " to finish first."
            return ["content": [["type": "text", "text": "Added to \(target.name)'s TODO board as a draft: \"\(item.title)\".\(waits) It runs only when the user presses Start on the board. Tell the user briefly."]], "isError": false]
        } catch TodoError.notFound where !after.isEmpty {
            return ProjectTools.failure("after: a TODO in it is no longer open on \(target.name)'s board (call todo_list again); nothing was added.")
        } catch { return ProjectTools.failure(error.localizedDescription) }
    }
}

extension TodoStore {
    // todo_edit's "cancelled", checked again in the one save: the asking chat's organization may write the list, and
    // only a TODO that is not running, done or cancelled changes. Returns the state it had (done/cancelled: unchanged).
    func cancelForAI(_ id: UUID, organization: String?) throws -> TodoItem.State {
        try update { data in
            guard let i = data.items.firstIndex(where: { $0.id == id }), let list = data.list(data.items[i].listID) else { throw TodoError.notFound }
            if let held = list.lock, held.organization != organization { throw TodoError.notFound }
            let state = data.items[i].state
            guard state != .running else { throw TodoError.busy }
            guard state != .done && state != .cancelled else { return state }
            data.items[i].state = .cancelled; data.items[i].unreported = false; data.items[i].wasParked = false
            return state
        }
    }
}
