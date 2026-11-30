import Foundation
import AILocalization

// Mendeley collections (the API's folders) from a chat: make, rename or move, delete, put documents in, take them out.
// Every call is read first (`folderPlan`: which folder, what is in it, what would change; no write). The app shows that
// on its card, and `folderApply` writes only that plan through `send`, so the tool's rule, the switch, the caller's gate
// and the login the plan was read in are checked before each write. Only the user's own folders: a group folder is refused.
// A lost answer is settled by reading the folders again, never by sending again on a guess.

/// One folder call, read and ready for the card, or an answer with nothing to write.
public struct MendeleyFolderPlan {
    let tool: String
    public internal(set) var title = ""
    public internal(set) var preview = ""    // ready: the card's lines; else the whole answer
    public internal(set) var ready = false   // true: `preview` is what Allow writes
    var failed = false
    var change: Change?
    var folderLabel = ""
    var documents: [String: String] = [:]          // id → the library's line for it
    var decided: [(id: String, outcome: String)] = []   // documents settled while reading (already there, not in the library)
    let generation: Int

    enum Change {
        case create(name: String, parent: String?)
        case update(folder: String, name: String?, parent: String??)   // parent: nil keeps it, .some(nil) is the top level
        case add(folder: String, documents: [String])
        case remove(folder: String, documents: [String])
        case delete(folder: String, below: Set<String>, papers: Set<String>)   // what the card counted
    }
}

/// The folder list with paths ("Field/Sub"), and the one way any tool turns a name, path or id into a folder.
struct MendeleyFolders {
    struct Folder: Equatable { let id: String, name: String, parent: String?, group: Bool }
    let all: [Folder]

    init(_ json: [[String: Any]]) {
        all = json.compactMap { item in
            guard let id = item["id"] as? String, Mendeley.safeID(id) else { return nil }
            let parent = (item["parent_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return Folder(id: id, name: item["name"] as? String ?? "", parent: parent, group: !(item["group_id"] as? String ?? "").isEmpty)
        }
    }

    var own: [Folder] { all.filter { !$0.group } }
    func folder(_ id: String?) -> Folder? { id.flatMap { id in all.first { $0.id == id } } }

    func path(_ folder: Folder) -> String {
        var names = [folder.name], seen: Set = [folder.id], up = folder.parent
        while let id = up, seen.insert(id).inserted, let next = self.folder(id) { names.insert(next.name, at: 0); up = next.parent }
        return names.joined(separator: "/")
    }
    func label(_ id: String?) -> String { folder(id).map { "\(path($0)) (\($0.id))" } ?? L("최상위", "top level") }
    func children(_ id: String?) -> [Folder] { own.filter { $0.parent == id } }

    func descendants(_ id: String) -> [Folder] {
        var found: [Folder] = [], queue = [id], seen: Set = [id]
        while !queue.isEmpty {
            let next = queue.removeFirst()
            for child in all where child.parent == next && seen.insert(child.id).inserted { found.append(child); queue.append(child.id) }
        }
        return found
    }

    /// The tree for the AI, one folder per line sorted by path.
    var tree: String {
        all.map { ($0, path($0)) }.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
            .map { "\($0.0.id) · \($0.1)" + ($0.0.group ? " (group)" : "") }.joined(separator: "\n")
    }

    static func same(_ a: String, _ b: String) -> Bool {
        Mendeley.squeeze(a).compare(Mendeley.squeeze(b), options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    /// An id, then a name, then a path. A name several folders share asks for the path or id; a group folder is refused.
    func pick(_ wanted: String) throws -> Folder {
        let wanted = Mendeley.squeeze(wanted)
        let steps = wanted.components(separatedBy: "/").map(Mendeley.squeeze).joined(separator: "/")
        var fits = all.filter { $0.id == wanted }
        if fits.isEmpty { fits = all.filter { Self.same($0.name, wanted) } }
        if fits.isEmpty { fits = all.filter { Self.same(path($0), steps) } }
        let mine = fits.filter { !$0.group }
        if mine.count == 1 { return mine[0] }
        if mine.isEmpty, !fits.isEmpty {
            throw MCPSession.Failure(message: L("'\(wanted)'는 그룹 폴더예요. 내 개인 폴더만 다뤄요.", "'\(wanted)' is a group folder; only your own folders are used."))
        }
        let list = (mine.isEmpty ? own : mine).map { "\(path($0)) (\($0.id))" }.sorted()
        throw MCPSession.Failure(message: mine.isEmpty
            ? L("내 폴더 중에 '\(wanted)'가 없어요.", "None of your folders is '\(wanted)'.") + "\n" + L("내 폴더: ", "Your folders: ") + (list.isEmpty ? "-" : list.joined(separator: ", "))
            : L("'\(wanted)' 폴더가 여러 개예요. 경로나 id로 골라 주세요: ", "Several folders are named '\(wanted)'; pick one by path or id: ") + list.joined(separator: ", "))
    }
}

extension Mendeley {
    static let folderCreate = "mendeley_folder_create", folderUpdate = "mendeley_folder_update", folderAdd = "mendeley_folder_add"
    static let folderRemove = "mendeley_folder_remove", folderDelete = "mendeley_folder_delete"
    /// The folder tools the app plans, shows on a card and applies.
    public static let folderTools: Set<String> = [folderCreate, folderUpdate, folderAdd, folderRemove, folderDelete]
    static let mostDocuments = 100

    /// One make at a time, so two calls never both see "not there yet" and both make it. A make whose answer was lost stays
    /// here (per login, place and name) until its folder shows up or `SaveLog.settle` has passed; the same make waits till then.
    private static let makeLock = NSLock()
    private static var unsettled: [String: Double] = [:]
    static func makeKey(_ name: String, _ parent: String?, _ generation: Int) -> String {
        "\(generation)|\(parent ?? "")|" + squeeze(name).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
    static func makeLanding(_ key: String) -> Bool { makeLock.locked { unsettled[key].map { SaveLog.clock() - $0 < SaveLog.settle } ?? false } }
    static let makeWaits = L("같은 폴더를 만든 요청의 결과가 아직 확인되지 않았어요. 몇 분 뒤 mendeley_folders로 확인해 주세요.",
                             "An earlier request to make this folder is still unconfirmed. Check with mendeley_folders in a few minutes.")

    func folderList() throws -> MendeleyFolders { MendeleyFolders(try whole("/folders", ["limit": "500"], accept: Self.folderType)) }

    func members(_ folder: String) throws -> Set<String> {
        Set(try whole("/folders/\(folder)/documents", ["limit": "500"], accept: Self.documentType).compactMap { $0["id"] as? String })
    }

    /// Reads what a folder call would change; writes nothing. Never on the main thread.
    public func folderPlan(_ tool: String, _ arguments: [String: Any]) -> MendeleyFolderPlan {
        var plan = MendeleyFolderPlan(tool: tool, generation: loginGeneration)
        func answer(_ text: String, failed: Bool = true) -> MendeleyFolderPlan { plan.preview = text; plan.failed = failed; return plan }
        func string(_ key: String) -> String? {
            (arguments[key] as? String).map(Self.squeeze).flatMap { $0.isEmpty ? nil : $0 }
        }
        func name(_ text: String) throws -> String {
            guard !text.contains("/") else {
                throw MCPSession.Failure(message: L("폴더 이름에 /는 쓸 수 없어요(경로를 나누는 데 써요).", "A folder name cannot contain / (it separates paths)."))
            }
            return text
        }
        guard Self.folderTools.contains(tool) else { return answer("Not a Mendeley folder tool: " + tool) }
        guard Self.isOn() else { return answer(L("Mendeley가 꺼져 있어요.", "Mendeley is switched off.")) }
        guard active else { return answer(L("Mendeley에 로그인되어 있지 않아요.", "Not signed in to Mendeley.")) }
        do {
            let folders = try folderList()
            switch tool {
            case Self.folderCreate:
                guard let wanted = string("name") else { return answer("Missing name.") }
                let new = try name(wanted), parent = try string("parent").map(folders.pick)
                if let same = folders.children(parent?.id).first(where: { MendeleyFolders.same($0.name, new) }) {
                    return answer(L("같은 위치에 같은 이름의 폴더가 이미 있어서 만들지 않았어요: ", "A folder with that name is already there, so none was made: ")
                                  + folders.label(same.id), failed: false)
                }
                if Self.makeLanding(Self.makeKey(new, parent?.id, plan.generation)) { return answer(Self.makeWaits) }
                plan.change = .create(name: new, parent: parent?.id)
                plan.title = L("Mendeley 폴더 만들기", "Make a Mendeley folder")
                let path = (parent.map { folders.path($0) + "/" } ?? "") + new
                plan.preview = [L("새 폴더: ", "New folder: ") + path, L("위치: ", "Where: ") + folders.label(parent?.id),
                                L("변경 전 → 변경 후", "Before → After"), L("• 폴더 없음 → '\(path)' 폴더", "• No folder → folder '\(path)'")]
                    .joined(separator: "\n") + (parent == nil ? "" : "\n" + L("만든 다음 상위 폴더 아래로 옮겨요.", "It is made, then moved under the parent."))

            case Self.folderUpdate:
                guard let wanted = string("folder") else { return answer("Missing folder.") }
                let folder = try folders.pick(wanted), newName = try string("name").map(name)
                let moves = arguments.keys.contains("parent")
                guard newName != nil || moves else { return answer(L("name이나 parent를 주세요.", "Give name or parent.")) }
                var parent = folder.parent
                if moves {
                    if let to = string("parent") {
                        let target = try folders.pick(to)
                        guard target.id != folder.id, !folders.descendants(folder.id).contains(target) else {
                            return answer(L("폴더를 자기 자신이나 자기 하위 폴더 안으로 옮길 수 없어요.", "A folder cannot move into itself or one of its own subfolders."))
                        }
                        parent = target.id
                    } else { parent = nil }
                }
                let final = newName ?? folder.name
                if final == folder.name, parent == folder.parent { return answer(L("바뀌는 것이 없어요: ", "Nothing changes: ") + folders.label(folder.id), failed: false) }
                if let clash = folders.children(parent).first(where: { $0.id != folder.id && MendeleyFolders.same($0.name, final) }) {
                    return answer(L("옮길 위치에 같은 이름의 폴더가 있어요: ", "A folder with that name is already there: ") + folders.label(clash.id))
                }
                plan.change = .update(folder: folder.id, name: final == folder.name ? nil : final, parent: parent == folder.parent ? nil : .some(parent))
                plan.folderLabel = folders.label(folder.id)
                plan.title = L("Mendeley 폴더 바꾸기", "Change a Mendeley folder")
                var lines = [L("폴더: ", "Folder: ") + plan.folderLabel, L("변경 전 → 변경 후", "Before → After")]
                if final != folder.name { lines.append(L("• 이름: ", "• Name: ") + "\(folder.name) → \(final)") }
                if parent != folder.parent { lines.append(L("• 위치: ", "• Where: ") + "\(folders.label(folder.parent)) → \(folders.label(parent))") }
                plan.preview = lines.joined(separator: "\n")

            case Self.folderAdd, Self.folderRemove:
                guard let wanted = string("folder") else { return answer("Missing folder.") }
                let folder = try folders.pick(wanted), ids = try documentIDs(arguments["document_ids"])
                let inside = try members(folder.id), adding = tool == Self.folderAdd
                plan.folderLabel = folders.label(folder.id)
                var chosen: [String] = []
                for id in ids {
                    if adding {
                        if inside.contains(id) { plan.decided.append((id, L("건너뜀: 이미 들어 있어요", "skipped: already in the folder"))); continue }
                        do {
                            guard let json = try get("/documents/" + id, ["view": "bib"], accept: Self.documentType).json else { throw MCPSession.Failure(message: "Mendeley sent no document.") }
                            plan.documents[id] = Self.line(json); chosen.append(id)
                        } catch let error as MCPSession.Failure where error.message.hasPrefix("Mendeley answered HTTP 404") {
                            plan.decided.append((id, L("실패: 라이브러리에 없는 문서예요", "failed: not in the library")))
                        } catch { plan.decided.append((id, L("실패: ", "failed: ") + Self.message(error))) }
                    } else {
                        guard inside.contains(id) else { plan.decided.append((id, L("건너뜀: 폴더에 없어요", "skipped: not in the folder"))); continue }
                        plan.documents[id] = (try? get("/documents/" + id, ["view": "bib"], accept: Self.documentType).json).map(Self.line) ?? id
                        chosen.append(id)
                    }
                }
                if chosen.isEmpty {
                    let failed = plan.decided.contains { $0.outcome.hasPrefix(L("실패", "failed")) }
                    return answer(Self.dataNote + ([L("폴더: ", "Folder: ") + plan.folderLabel, L("바꿀 것이 없어요.", "Nothing to change.")]
                                                   + plan.decided.map { "- \($0.id): \($0.outcome)" }).joined(separator: "\n"), failed: failed)
                }
                plan.change = adding ? .add(folder: folder.id, documents: chosen) : .remove(folder: folder.id, documents: chosen)
                plan.title = adding ? L("Mendeley 폴더에 넣기", "Put papers in a Mendeley folder") : L("Mendeley 폴더에서 빼기", "Take papers out of a Mendeley folder")
                var lines = [L("폴더: ", "Folder: ") + plan.folderLabel,
                             (adding ? L("넣을 문서 \(chosen.count)개:", "\(chosen.count) to put in:") : L("뺄 문서 \(chosen.count)개:", "\(chosen.count) to take out:"))]
                lines += chosen.map { "• " + plan.documents[$0]! }
                if !plan.decided.isEmpty { lines.append(L("그대로 두는 것:", "Left as they are:")); lines += plan.decided.map { "• \($0.id): \($0.outcome)" } }
                lines.append(L("변경 전 → 변경 후", "Before → After"))
                lines.append(adding ? L("• 폴더에 없음 → 폴더에 추가", "• Not in the folder → in the folder")
                                    : L("• 폴더에 있음 → 폴더 연결만 끊음. 문서는 라이브러리에 남아요.", "• In the folder → only unlinked from it. The papers stay in the library."))
                plan.preview = lines.joined(separator: "\n")

            default:   // delete
                guard let wanted = string("folder") else { return answer("Missing folder.") }
                let folder = try folders.pick(wanted), below = folders.descendants(folder.id), inside = try members(folder.id), count = inside.count
                plan.change = .delete(folder: folder.id, below: Set(below.map(\.id)), papers: inside)
                plan.folderLabel = folders.label(folder.id)
                plan.title = L("Mendeley 폴더 삭제", "Delete a Mendeley folder")
                var lines = [L("삭제할 폴더: ", "Folder to delete: ") + plan.folderLabel,
                             L("하위 폴더: \(below.count)개", "Subfolders: \(below.count)"), L("들어 있는 문서: \(count)개", "Papers in it: \(count)")]
                if !below.isEmpty {
                    lines.append(L("⚠️ 하위 폴더가 있어요: ", "⚠️ It has subfolders: ") + below.map { folders.path($0) }.sorted().joined(separator: ", ")
                                 + L(". Mendeley가 하위 폴더를 어떻게 처리하는지는 문서에 없어요.", ". Mendeley does not document what happens to them."))
                }
                lines.append(L("문서는 라이브러리에 남아요(폴더만 삭제).", "The papers stay in the library (only the folder goes)."))
                plan.preview = lines.joined(separator: "\n")
            }
        } catch { return answer(Self.message(error)) }
        plan.ready = true
        return plan
    }

    func documentIDs(_ value: Any?, key: String = "document_ids") throws -> [String] {
        let raw = value as? [String] ?? (value as? String).map { $0.components(separatedBy: ",") } ?? []
        var ids: [String] = []
        for id in raw.map(Self.squeeze) where !id.isEmpty && !ids.contains(id) {
            guard Self.safeID(id) else { throw MCPSession.Failure(message: "Not a Mendeley id: \(id)") }
            ids.append(id)
        }
        guard !ids.isEmpty else { throw MCPSession.Failure(message: "Missing \(key).") }
        guard ids.count <= Self.mostDocuments else { throw MCPSession.Failure(message: "At most \(Self.mostDocuments) documents per call.") }
        return ids
    }

    /// Writes what the plan showed; a plan with nothing to write gives its answer. `still` is asked right before every write
    /// (the chat's own rules). An MCP result. Never on the main thread.
    public func folderApply(_ plan: MendeleyFolderPlan, still: @escaping () -> String? = { nil }) -> [String: Any] {
        func result(_ lines: [String], error: Bool) -> [String: Any] {
            ["content": [["type": "text", "text": Self.dataNote + lines.joined(separator: "\n")]], "isError": error]
        }
        guard plan.ready, let change = plan.change else { return ["content": [["type": "text", "text": plan.preview]], "isError": plan.failed] }
        guard loginGeneration == plan.generation else { return Self.failure(Self.switched) }
        func send(_ method: WriteMethod, _ path: String, _ body: [String: Any], type: String = Self.folderType, accept: String? = nil) -> Answer {
            var headers = ["Content-Type": type]
            if let accept { headers["Accept"] = accept }
            let data = method == .delete ? nil : try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            return self.send(method: method, path: path, body: data, headers: headers, tool: plan.tool, pin: plan.generation, gate: still)
        }
        func ok(_ answer: Answer) -> Bool { if case .answered(let reply) = answer { return (200...299).contains(reply.status) }; return false }
        func missing(_ answer: Answer) -> Bool { if case .answered(let reply) = answer { return reply.status == 404 }; return false }
        // A read that settles or checks a write counts only in the login the plan was read in.
        func read<T>(_ body: () throws -> T) -> T? {
            guard loginGeneration == plan.generation, let value = try? body(), loginGeneration == plan.generation else { return nil }
            return value
        }
        let unread = L("폴더 목록을 읽지 못했어요.", "The folder list could not be read.")
        let changed = L(" 카드를 띄운 뒤 폴더가 바뀌었어요. 다시 호출해서 새 카드로 확인해 주세요.", " The folders changed after the card was shown; call again for a new card.")
        let again = L(" 다시 보내기 전에 mendeley_folders로 확인해 주세요.", " Check with mendeley_folders before sending it again.")

        switch change {
        case .create(let name, let parent):
            Self.makeLock.lock(); defer { Self.makeLock.unlock() }
            let key = Self.makeKey(name, parent, plan.generation)
            func unsettled() { Self.unsettled[key] = SaveLog.clock() }
            // Read again right before the write: one made meanwhile is not made twice, and a lost answer is matched only
            // against folders that were not there just before this POST.
            guard let before = read({ try folderList() }) else { return result([L("폴더를 만들지 않았어요: ", "No folder was made: ") + unread], error: true) }
            if let same = before.children(parent).first(where: { MendeleyFolders.same($0.name, name) }) {
                Self.unsettled[key] = nil
                return result([L("같은 위치에 같은 이름의 폴더가 이미 있어서 만들지 않았어요: ", "A folder with that name is already there, so none was made: ") + before.label(same.id)], error: false)
            }
            if let landing = Self.unsettled[key], SaveLog.clock() - landing < SaveLog.settle { return result([Self.makeWaits], error: true) }
            if let parent, before.folder(parent).map({ $0.group }) != false {
                return result([L("폴더를 만들지 않았어요: 상위 폴더가 없어졌어요.", "No folder was made: the parent is gone.") + changed], error: true)
            }
            let known = Set(before.all.map(\.id))
            let answer = send(.post, "/folders", ["name": name], accept: Self.folderType)
            var made: String?
            if ok(answer), case .answered(let reply) = answer, let id = reply.json?["id"] as? String, Self.safeID(id) { made = id }
            else if let refused = answer.refused { return result([L("폴더를 만들지 않았어요: ", "No folder was made: ") + refused], error: true) }
            else {
                guard let now = read({ try folderList() }) else { unsettled(); return result([L("폴더 만들기: 확인 중: ", "Make folder: unclear: ") + answer.lost + again], error: true) }
                let fresh = now.own.filter { !known.contains($0.id) && MendeleyFolders.same($0.name, name) && ($0.parent == nil || $0.parent == parent) }
                // Only one new folder of that name is surely this call's; with several, none is moved.
                guard fresh.count == 1 else {
                    if fresh.isEmpty, !answer.mayLand {
                        return result([L("폴더를 만들지 않았어요: ", "No folder was made: ") + answer.lost + L(" 목록에 없어서 다시 시도해도 돼요.", " It is not listed, so trying again is safe.")], error: true)
                    }
                    unsettled()
                    return result([L("폴더 만들기: 확인 중: ", "Make folder: unclear: ") + answer.lost
                                   + (fresh.isEmpty ? L(" 목록에 아직 없어요.", " It is not listed yet.")
                                                    : L(" 같은 이름의 새 폴더가 여러 개라 어느 것인지 알 수 없어요.", " Several new folders have that name, so which one is this call's is unclear."))
                                   + again], error: true)
                }
                made = fresh[0].id
            }
            Self.unsettled[key] = nil
            guard let id = made else { return result(["Mendeley sent no folder."], error: true) }
            guard let parent else { return result([L("폴더를 만들었어요: ", "Made the folder: ") + "\(name) (\(id))"], error: false) }
            // Mendeley documents only the name for a new folder, so it is moved under the parent afterwards.
            let moved = send(.patch, "/folders/\(id)", ["parent_id": parent])
            let landed = ok(moved) || (moved.refused == nil && read({ try folderList() })?.folder(id)?.parent == parent)
            if landed {
                let label = read({ try folderList() })?.label(id) ?? "\(name) (\(id))"
                return result([L("폴더를 만들었어요: ", "Made the folder: ") + label], error: false)
            }
            return result([L("폴더는 최상위에 만들었지만 상위 폴더 아래로 옮기지 못했어요: ", "The folder was made at the top level but not moved under the parent: ")
                           + "\(name) (\(id)) — " + (moved.refused ?? moved.lost),
                           L("mendeley_folder_update로 다시 옮길 수 있어요.", "Move it with mendeley_folder_update.")], error: true)

        case .update(let folder, let name, let parent):
            // The tree may have changed while the card was open: the folder, its new place and the name are checked on the newest list.
            let no = L("폴더를 바꾸지 않았어요: ", "The folder was not changed: ")
            guard let before = read({ try folderList() }) else { return result([no + unread], error: true) }
            guard let current = before.folder(folder), !current.group else { return result([no + L("폴더가 없어졌어요.", "The folder is gone.") + changed], error: true) }
            if let target = parent ?? nil {
                guard let to = before.folder(target), !to.group else { return result([no + L("옮길 상위 폴더가 없어졌어요.", "The new parent is gone.") + changed], error: true) }
                guard to.id != folder, !before.descendants(folder).contains(to) else {
                    return result([no + L("상위 폴더가 이 폴더의 하위로 들어가서 옮기면 순환이 생겨요.", "The new parent is now inside this folder, so the move would make a loop.") + changed], error: true)
                }
            }
            let finalName = name ?? current.name, finalParent = parent ?? current.parent
            if let clash = before.children(finalParent).first(where: { $0.id != folder && MendeleyFolders.same($0.name, finalName) }) {
                return result([no + L("그 위치에 같은 이름의 폴더가 생겼어요: ", "A folder with that name is there now: ") + before.label(clash.id) + changed], error: true)
            }
            var body: [String: Any] = [:]
            if let name { body["name"] = name }
            if let parent { body["parent_id"] = parent.map { $0 as Any } ?? NSNull() }   // null: the top level
            let answer = send(.patch, "/folders/\(folder)", body)
            func matches(_ list: MendeleyFolders?) -> Bool {
                guard let now = list?.folder(folder) else { return false }
                return (name.map { $0 == now.name } ?? true) && (parent.map { $0 == now.parent } ?? true)
            }
            if ok(answer) { return result([L("폴더를 바꿨어요: ", "Changed the folder: ") + (read({ try folderList() })?.label(folder) ?? folder)], error: false) }
            if let refused = answer.refused { return result([L("폴더를 바꾸지 않았어요: ", "The folder was not changed: ") + refused], error: true) }
            let now = read({ try folderList() })
            if matches(now) { return result([L("폴더를 바꿨어요: ", "Changed the folder: ") + (now?.label(folder) ?? folder)], error: false) }
            return result([(answer.mayLand ? L("폴더 바꾸기: 확인 중: ", "Change folder: unclear: ") : L("폴더를 바꾸지 않았어요: ", "The folder was not changed: ")) + answer.lost + again],
                          error: true)

        case .add(let folder, let ids), .remove(let folder, let ids):
            let adding: Bool = { if case .add = change { return true }; return false }()
            var outcomes: [String: String] = [:], lost: [String: Answer] = [:]
            for id in ids {
                let answer = adding ? send(.post, "/folders/\(folder)/documents", ["id": id], type: Self.documentType)
                                    : send(.delete, "/folders/\(folder)/documents/\(id)", [:])
                if ok(answer) { outcomes[id] = L("완료", "done") }
                else if !adding, missing(answer) { outcomes[id] = L("건너뜀: 이미 폴더에 없어요", "skipped: no longer in the folder") }
                else if let refused = answer.refused { outcomes[id] = L("실패: ", "failed: ") + refused }
                else { lost[id] = answer }
            }
            if !lost.isEmpty {
                let now = read({ try members(folder) })
                for (id, answer) in lost {
                    if let now, now.contains(id) == adding { outcomes[id] = L("완료", "done") }
                    else if now == nil || answer.mayLand { outcomes[id] = L("확인 중: ", "unclear: ") + answer.lost + again }
                    else { outcomes[id] = L("실패: ", "failed: ") + answer.lost + L(" 다시 시도해도 돼요.", " Trying again is safe.") }
                }
            }
            let all = ids.map { (id: $0, outcome: outcomes[$0]!) } + plan.decided
            let failed = all.contains { !$0.outcome.hasPrefix(L("완료", "done")) && !$0.outcome.hasPrefix(L("건너뜀", "skipped")) }
            var lines = [(adding ? L("폴더에 넣기: ", "Put in folder: ") : L("폴더에서 빼기: ", "Taken out of folder: ")) + plan.folderLabel]
            lines += all.map { "- " + (plan.documents[$0.id] ?? $0.id) + ": " + $0.outcome }
            if !adding { lines.append(L("문서는 라이브러리에 남아 있어요.", "The papers stay in the library.")) }
            return result(lines, error: failed)

        case .delete(let folder, let below, let papers):
            // What the card counted is checked again: a subfolder or paper added meanwhile needs a new card.
            let no = L("폴더를 삭제하지 않았어요: ", "The folder was not deleted: ")
            guard let before = read({ try folderList() }) else { return result([no + unread], error: true) }
            guard before.folder(folder) != nil else { return result([L("폴더가 이미 없어요. 아무것도 보내지 않았어요: ", "The folder is already gone; nothing was sent: ") + plan.folderLabel], error: false) }
            guard let inside = read({ try members(folder) }) else { return result([no + L("폴더의 문서 목록을 읽지 못했어요.", "The folder's papers could not be read.")], error: true) }
            let belowNow = Set(before.descendants(folder).map(\.id))
            guard belowNow == below, inside == papers else {
                return result([no + L("하위 폴더 \(below.count)→\(belowNow.count)개, 문서 \(papers.count)→\(inside.count)개.", "Subfolders \(below.count)→\(belowNow.count), papers \(papers.count)→\(inside.count).") + changed], error: true)
            }
            let answer = send(.delete, "/folders/\(folder)", [:])
            let deleted = L("폴더를 삭제했어요: ", "Deleted the folder: ") + plan.folderLabel + L(" 문서는 라이브러리에 남아 있어요.", " The papers stay in the library.")
            if ok(answer) || missing(answer) { return result([deleted], error: false) }
            if let refused = answer.refused { return result([L("폴더를 삭제하지 않았어요: ", "The folder was not deleted: ") + refused], error: true) }
            guard let now = read({ try folderList() }) else { return result([L("폴더 삭제: 확인 중: ", "Delete folder: unclear: ") + answer.lost + again], error: true) }
            if now.folder(folder) == nil { return result([deleted], error: false) }
            return result([(answer.mayLand ? L("폴더 삭제: 확인 중: ", "Delete folder: unclear: ") : L("폴더를 삭제하지 않았어요: ", "The folder was not deleted: ")) + answer.lost + again],
                          error: true)
        }
    }
}
