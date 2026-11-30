import Foundation
import AILocalization

// Mendeley documents from a chat (tools 3/7): change an item's fields, send items to the trash and back, delete items or one
// attached file for good. The folder tools' shape: `documentPlan` reads what would change (no write), the app shows that on
// one card, and `documentApply` writes only that plan through `send`. A lost answer is settled by reading, never by sending
// again. After an item or file goes, its cached PDFs and the save progress on it are dropped, so a later PDF save never reuses
// an item that is gone.

/// One document call, read and ready for the card, or an answer with nothing to write.
public struct MendeleyDocumentPlan {
    let tool: String
    public internal(set) var title = ""
    public internal(set) var preview = ""    // ready: the card's lines; else the whole answer
    public internal(set) var ready = false   // true: `preview` is what Allow writes
    var failed = false
    var change: Change?
    var documents: [String: String] = [:]          // id → the library's (or trash's) line for it
    var files: [String: [String]] = [:]            // document → its file ids, for the local PDF cache
    var decided: [(id: String, outcome: String)] = []   // settled while reading (already in the trash, unknown)
    let generation: Int

    enum Change {
        case update(document: String, body: [String: Any], modified: String)   // modified: last_modified the card was read at
        case trash([String]), restore([String])
        case delete([String], inTrash: Set<String>)
        case deleteFile(file: String, document: String, name: String, hash: String?)
    }
}

extension Mendeley {
    static let documentUpdate = "mendeley_document_update", documentTrash = "mendeley_document_trash", trashList = "mendeley_trash"
    static let trashRestore = "mendeley_trash_restore", documentDelete = "mendeley_document_delete", fileDelete = "mendeley_file_delete"
    /// The document writes the app plans, shows on a card and applies.
    public static let documentTools: Set<String> = [documentUpdate, documentTrash, trashRestore, documentDelete, fileDelete]
    static let updatable = ["title", "type", "authors", "year", "source", "volume", "issue", "pages", "identifiers",
                            "keywords", "tags", "abstract", "notes", "read", "starred", "websites"]
    static let identifierKeys = ["doi", "arxiv", "pmid", "isbn", "issn"]
    static let documentTypes = ["journal", "book", "generic", "book_section", "conference_proceedings", "working_paper", "report", "web_page",
                                "thesis", "magazine_article", "statute", "patent", "newspaper_article", "computer_program", "hearing",
                                "television_broadcast", "encyclopedia_article", "case", "film", "bill"]

    /// Reads what a document call would change; writes nothing. Never on the main thread.
    public func documentPlan(_ tool: String, _ arguments: [String: Any]) -> MendeleyDocumentPlan {
        var plan = MendeleyDocumentPlan(tool: tool, generation: loginGeneration)
        guard Self.documentTools.contains(tool) else { plan.preview = "Not a Mendeley document tool: " + tool; plan.failed = true; return plan }
        guard Self.isOn() else { plan.preview = L("Mendeley가 꺼져 있어요.", "Mendeley is switched off."); plan.failed = true; return plan }
        guard active else { plan.preview = L("Mendeley에 로그인되어 있지 않아요.", "Not signed in to Mendeley."); plan.failed = true; return plan }
        do {
            switch tool {
            case Self.documentUpdate: try planUpdate(&plan, arguments)
            case Self.fileDelete: try planFile(&plan, arguments)
            default: try planMany(&plan, arguments)
            }
        } catch { plan.preview = Self.message(error); plan.failed = true; plan.ready = false }
        return plan
    }

    /// The document or nil when Mendeley says 404.
    private func found(_ path: String, _ query: [String: String] = [:]) throws -> [String: Any]? {
        do { return try get(path, query, accept: Self.documentType).json ?? [:] }
        catch let error as MCPSession.Failure where error.message.hasPrefix("Mendeley answered HTTP 404") { return nil }
    }

    /// A document's file ids; a list that cannot be read stops the plan, so no cached PDF is left behind after it goes.
    private func fileIDs(_ document: String) throws -> [String] {
        try whole("/files", ["document_id": document], accept: Self.fileType)
            .filter { $0["document_id"] as? String == document }.compactMap { $0["id"] as? String }
    }

    // MARK: Update

    private func planUpdate(_ plan: inout MendeleyDocumentPlan, _ arguments: [String: Any]) throws {
        func fail(_ text: String) -> MCPSession.Failure { .init(message: text) }
        let id = (arguments["id"] as? String).map(Self.squeeze) ?? ""
        guard !id.isEmpty else { throw fail("Missing id.") }
        guard Self.safeID(id) else { throw fail("Not a Mendeley id: id") }
        guard arguments["fields"] == nil || arguments["fields"] is [String: Any] else { throw fail("fields must be an object.") }
        let fields = arguments["fields"] as? [String: Any] ?? [:]
        let unknown = fields.keys.filter { !Self.updatable.contains($0) }.sorted()
        guard unknown.isEmpty else {
            throw fail(L("바꿀 수 없는 필드예요: ", "These fields cannot be changed: ") + unknown.joined(separator: ", ") + "\n"
                       + L("바꿀 수 있는 필드: ", "Fields that can be changed: ") + Self.updatable.joined(separator: ", "))
        }
        let adding = try Self.texts(arguments["add_tags"], "add_tags") ?? [], removing = try Self.texts(arguments["remove_tags"], "remove_tags") ?? []
        guard !fields.isEmpty || !adding.isEmpty || !removing.isEmpty else { throw fail(L("fields, add_tags나 remove_tags를 주세요.", "Give fields, add_tags or remove_tags.")) }
        var wanted: [String: Any] = [:]
        for (key, value) in fields { wanted[key] = try Self.checked(key, value) }

        guard let current = try found("/documents/" + id, ["view": "all"]) else {
            throw fail(L("라이브러리에 없는 문서예요(휴지통에 있으면 mendeley_trash로 확인해 주세요): ", "Not a document in the library (if it is in the trash, see mendeley_trash): ") + id)
        }
        guard let modified = current["last_modified"] as? String, Self.httpDate(modified) != nil else {
            throw fail(L("Mendeley가 문서의 마지막 수정 시각을 보내지 않아서, 다른 곳의 수정을 덮어쓰지 않도록 고치지 않았어요.",
                         "Mendeley sent no last-modified time for the document, so it is not changed (an edit made elsewhere could be overwritten)."))
        }
        // Identifiers are merged into the current ones (null drops one), so giving a DOI never loses the PMID.
        if let given = wanted["identifiers"] as? [String: Any] {
            var merged = current["identifiers"] as? [String: Any] ?? [:]
            for (key, value) in given { merged[key] = value is NSNull ? nil : value }
            wanted["identifiers"] = merged.isEmpty ? NSNull() : merged
        }
        var notes: [String] = []
        if !adding.isEmpty || !removing.isEmpty {
            let base = wanted["tags"] is NSNull ? [] : (wanted["tags"] as? [String] ?? current["tags"] as? [String] ?? [])
            let missing = removing.filter { tag in !base.contains { MendeleyFolders.same($0, tag) } }
            var tags = base.filter { tag in !removing.contains { MendeleyFolders.same($0, tag) } }
            for tag in adding where !tags.contains(where: { MendeleyFolders.same($0, tag) }) { tags.append(tag) }
            wanted["tags"] = tags.isEmpty ? NSNull() : tags
            if !missing.isEmpty { notes.append(L("이 문서에 없는 태그라 뺄 것이 없어요: ", "Not tags of this document, nothing to take off: ") + missing.joined(separator: ", ")) }
        }
        var body: [String: Any] = [:], lines: [String] = []
        for key in Self.updatable {
            guard let value = wanted[key] else { continue }
            guard !Self.same(value, current[key]) else { continue }
            var before = Self.shown(key, current[key]), after = Self.shown(key, value)
            if before == after { (before, after) = (Self.raw(current[key]), Self.raw(value)) }   // e.g. only the notes' markup changes
            body[key] = value
            lines.append("• \(key): \(Self.cut(before)) → \(Self.cut(after))")
        }
        let line = Self.line(current)
        guard !body.isEmpty else {
            plan.preview = Self.dataNote + ([L("바뀌는 것이 없어요: ", "Nothing changes: ") + line] + notes).joined(separator: "\n")
            return
        }
        plan.change = .update(document: id, body: body, modified: modified)
        plan.documents[id] = line
        plan.title = L("Mendeley 문서 고치기", "Change a Mendeley document")
        plan.preview = ([L("문서: ", "Document: ") + line, L("변경 전 → 변경 후", "Before → After")] + lines + notes
                        + [L("카드가 떠 있는 동안 다른 곳에서 이 문서를 고치면 쓰지 않아요.", "If the document is changed elsewhere while this card is open, nothing is written.")])
            .joined(separator: "\n")
        plan.ready = true
    }

    static func isBool(_ number: NSNumber) -> Bool { CFGetTypeID(number) == CFBooleanGetTypeID() }

    /// A list of texts, trimmed, empty ones and repeats left out; nil when not given.
    static func texts(_ value: Any?, _ key: String) throws -> [String]? {
        guard let value, !(value is NSNull) else { return nil }
        guard let list = value as? [Any], list.allSatisfy({ $0 is String }) else { throw MCPSession.Failure(message: "\(key) must be a list of texts.") }
        var out: [String] = []
        for item in list.compactMap({ ($0 as? String).map(squeeze) }) where !item.isEmpty && !out.contains(where: { MendeleyFolders.same($0, item) }) { out.append(item) }
        return out
    }

    /// One field's new value in the form PATCH sends; NSNull clears it. Title, type, read and starred cannot be cleared.
    static func checked(_ key: String, _ value: Any) throws -> Any {
        func bad(_ want: String) -> MCPSession.Failure { .init(message: L("\(key) 값이 맞지 않아요: \(want)", "\(key) must be \(want).")) }
        let clearable = !["title", "type", "read", "starred"].contains(key)
        if value is NSNull { guard clearable else { throw bad(L("비울 수 없어요", "set, not null")) }; return NSNull() }
        switch key {
        case "title", "source", "volume", "issue", "pages", "abstract", "notes":
            let text: String
            if let string = value as? String { text = string.trimmingCharacters(in: .whitespacesAndNewlines) }
            else if let number = value as? NSNumber, !isBool(number), ["volume", "issue", "pages"].contains(key) { text = number.stringValue }
            else { throw bad(L("텍스트", "text")) }
            if text.isEmpty { guard clearable else { throw bad(L("빈 텍스트가 아닌 값", "a text that is not empty")) }; return NSNull() }
            return text
        case "type":
            guard let type = value as? String, documentTypes.contains(type) else { throw bad(documentTypes.joined(separator: ", ")) }
            return type
        case "year":
            guard let number = value as? NSNumber, !isBool(number), number.doubleValue.rounded() == number.doubleValue,
                  (0...3000).contains(number.intValue) else { throw bad(L("연도(정수)", "a year (whole number)")) }
            return number.intValue
        case "read", "starred":
            guard let number = value as? NSNumber, isBool(number) else { throw bad("true / false") }
            return number.boolValue
        case "authors":
            guard let people = value as? [Any] else { throw bad(L("{first_name, last_name} 목록", "a list of {first_name, last_name}")) }
            let list = try people.map { item -> [String: Any] in
                guard let person = item as? [String: Any], Set(person.keys).isSubset(of: ["first_name", "last_name"]),
                      person["first_name"] == nil || person["first_name"] is String,
                      let last = (person["last_name"] as? String).map(squeeze), !last.isEmpty else {
                    throw bad(L("{first_name, last_name} 목록(last_name 필수)", "a list of {first_name, last_name} with last_name"))
                }
                let first = (person["first_name"] as? String).map(squeeze) ?? ""
                return first.isEmpty ? ["last_name": last] : ["first_name": first, "last_name": last]
            }
            return list.isEmpty ? NSNull() : list
        case "identifiers":
            guard let ids = value as? [String: Any] else { throw bad(L("객체", "an object")) }
            let unknown = ids.keys.filter { !identifierKeys.contains($0) }.sorted()
            guard unknown.isEmpty else { throw bad(identifierKeys.joined(separator: ", ") + L("만 가능, 받은 것: ", " only, got: ") + unknown.joined(separator: ", ")) }
            var out: [String: Any] = [:]
            for (name, item) in ids {
                if item is NSNull { out[name] = NSNull(); continue }
                guard let text = (item as? String).map(squeeze) else { throw bad(L("텍스트 값", "text values")) }
                out[name] = text.isEmpty ? NSNull() : text
            }
            return out
        default:   // keywords, tags, websites
            let list = try texts(value, key) ?? []
            return list.isEmpty ? NSNull() : list
        }
    }

    /// A value as JSON with empty texts, lists and objects (and null) left out: what decides whether a field changes.
    static func canonical(_ value: Any?) -> Data? {
        func strip(_ value: Any?) -> Any? {
            switch value {
            case nil, is NSNull: return nil
            case let text as String: return text.isEmpty ? nil : text
            case let list as [Any]: let out = list.compactMap(strip); return out.isEmpty ? nil : out
            case let object as [String: Any]: let out = object.compactMapValues(strip); return out.isEmpty ? nil : out
            default: return value
            }
        }
        return strip(value).flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]) }
    }
    static func same(_ one: Any?, _ other: Any?) -> Bool { canonical(one) == canonical(other) }
    static func raw(_ value: Any?) -> String { canonical(value).flatMap { String(data: $0, encoding: .utf8) } ?? L("(없음)", "(none)") }

    /// A field for the card (notes as plain text); `same` decides whether it changes.
    static func shown(_ key: String, _ value: Any?) -> String {
        let none = L("(없음)", "(none)")
        guard let value, !(value is NSNull) else { return none }
        switch value {
        case let number as NSNumber where isBool(number): return number.boolValue ? "true" : "false"
        case let text as String:
            let plain = key == "notes" ? Mendeley.plain(text) : text
            return plain.isEmpty ? none : plain
        case let number as NSNumber: return number.stringValue
        case let people as [[String: Any]]:
            let names = people.map { person -> String in
                let last = person["last_name"] as? String ?? "", first = person["first_name"] as? String ?? ""
                return first.isEmpty ? last : "\(last), \(first)"
            }
            return names.isEmpty ? none : names.joined(separator: "; ")
        case let list as [String]: return list.isEmpty ? none : list.joined(separator: ", ")
        case let ids as [String: Any]:
            let names = ids.keys.filter { !(ids[$0] is NSNull) }.sorted()
            return names.isEmpty ? none : names.map { "\($0) \(ids[$0]!)" }.joined(separator: ", ")
        default: return "\(value)"
        }
    }

    static func cut(_ text: String, _ most: Int = 200) -> String {
        let flat = squeeze(text)
        return flat.count > most ? String(flat.prefix(most)) + "…" : flat
    }

    static func isoDate(_ iso: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
    }

    /// Mendeley's last_modified as an HTTP date for If-Unmodified-Since, rounded up to the whole second: HTTP dates have
    /// no milliseconds, and rounding down would make the document look changed after it.
    static func httpDate(_ iso: String) -> String? {
        guard let date = isoDate(iso) else { return nil }
        let out = DateFormatter()
        out.locale = Locale(identifier: "en_US_POSIX"); out.timeZone = TimeZone(identifier: "GMT")
        out.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return out.string(from: Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.up)))
    }

    /// Seconds until the second after last_modified's is over, when that is soon (at most 2 s); nil: no wait.
    static func secondLeft(_ iso: String, now: Double) -> Double? {
        guard let date = isoDate(iso) else { return nil }
        let left = date.timeIntervalSince1970.rounded(.up) + 0.05 - now
        return left > 0 && left <= 2 ? left : nil
    }
    static var pause: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }

    /// Whether a read document shows what the PATCH sent (a lost answer).
    static func applied(_ body: [String: Any], to document: [String: Any]) -> Bool {
        body.allSatisfy { key, value in
            if let ids = value as? [String: Any] {
                let now = document["identifiers"] as? [String: Any] ?? [:]
                return ids.allSatisfy { same($0.value, now[$0.key]) }
            }
            return same(value, document[key])
        }
    }

    // MARK: Trash, restore, delete

    private func planMany(_ plan: inout MendeleyDocumentPlan, _ arguments: [String: Any]) throws {
        let ids = try documentIDs(arguments["ids"], key: "ids")
        let failed = L("실패: ", "failed: ")
        var chosen: [String] = [], inTrash: Set<String> = []
        for id in ids {
            do {
                switch plan.tool {
                case Self.documentTrash:
                    if let document = try found("/documents/" + id, ["view": "bib"]) {
                        plan.documents[id] = Self.line(document); plan.files[id] = try fileIDs(id); chosen.append(id)
                    } else if case .yes = exists("/trash/" + id, accept: Self.documentType) {
                        plan.decided.append((id, L("건너뜀: 이미 휴지통에 있어요", "skipped: already in the trash")))
                    } else { plan.decided.append((id, failed + L("라이브러리에 없는 문서예요", "not in the library"))) }
                case Self.trashRestore:
                    if let document = try found("/trash/" + id) {
                        plan.documents[id] = Self.line(document); chosen.append(id)
                    } else if case .yes = exists("/documents/" + id, accept: Self.documentType) {
                        plan.decided.append((id, L("건너뜀: 이미 라이브러리에 있어요", "skipped: already in the library")))
                    } else { plan.decided.append((id, failed + L("휴지통에 없는 문서예요", "not in the trash"))) }
                default:   // delete for good: from the library, or from the trash when it is there
                    if let document = try found("/documents/" + id, ["view": "bib"]) {
                        plan.documents[id] = Self.line(document)
                    } else if let document = try found("/trash/" + id) {
                        plan.documents[id] = Self.line(document); inTrash.insert(id)
                    } else { plan.decided.append((id, failed + L("라이브러리에도 휴지통에도 없어요", "neither in the library nor in the trash"))); continue }
                    plan.files[id] = try fileIDs(id); chosen.append(id)
                }
            } catch { plan.decided.append((id, failed + Self.message(error))) }
        }
        let left = plan.decided.map { "• \($0.id): \($0.outcome)" }
        guard !chosen.isEmpty else {
            plan.failed = plan.decided.contains { $0.outcome.hasPrefix(failed) }
            plan.preview = Self.dataNote + ([L("바꿀 것이 없어요.", "Nothing to change.")] + left).joined(separator: "\n")
            return
        }
        var lines: [String]
        switch plan.tool {
        case Self.documentTrash:
            plan.change = .trash(chosen)
            plan.title = L("Mendeley 휴지통으로 보내기", "Move papers to the Mendeley trash")
            lines = [L("휴지통으로 보낼 문서 \(chosen.count)개:", "\(chosen.count) to move to the trash:")] + chosen.map { "• " + plan.documents[$0]! }
            if !left.isEmpty { lines += [L("그대로 두는 것:", "Left as they are:")] + left }
            lines += [L("변경 전 → 변경 후", "Before → After"), L("• 라이브러리 → 휴지통", "• Library → trash"),
                      L("휴지통에서 복원 가능(mendeley_trash_restore).", "Can be restored from the trash (mendeley_trash_restore).")]
        case Self.trashRestore:
            plan.change = .restore(chosen)
            plan.title = L("Mendeley 휴지통에서 복원", "Restore papers from the Mendeley trash")
            lines = [L("복원할 문서 \(chosen.count)개:", "\(chosen.count) to restore:")] + chosen.map { "• " + plan.documents[$0]! }
            if !left.isEmpty { lines += [L("그대로 두는 것:", "Left as they are:")] + left }
            lines += [L("변경 전 → 변경 후", "Before → After"), L("• 휴지통 → 라이브러리", "• Trash → library")]
        default:
            plan.change = .delete(chosen, inTrash: inTrash)
            plan.title = L("Mendeley 문서 영구 삭제", "Delete Mendeley papers for good")
            lines = [L("영구 삭제할 문서 \(chosen.count)개:", "\(chosen.count) to delete for good:")]
                + chosen.map { (inTrash.contains($0) ? L("• [휴지통] ", "• [trash] ") : L("• [라이브러리] ", "• [library] ")) + plan.documents[$0]! }
            if !left.isEmpty { lines += [L("그대로 두는 것:", "Left as they are:")] + left }
            lines += [L("변경 전 → 변경 후", "Before → After"),
                      L("• 라이브러리·휴지통 → 영구 삭제(휴지통을 거치지 않아요). 복원할 수 없어요.", "• Library or trash → deleted for good (not through the trash). It cannot be restored."),
                      L("복원할 수 있게 지우려면 휴지통으로 보내세요(mendeley_document_trash).", "To remove papers so they can be restored, move them to the trash (mendeley_document_trash).")]
        }
        plan.preview = lines.joined(separator: "\n")
        plan.ready = true
    }

    // MARK: One attached file

    private func planFile(_ plan: inout MendeleyDocumentPlan, _ arguments: [String: Any]) throws {
        func string(_ key: String) -> String? { (arguments[key] as? String).map(Self.squeeze).flatMap { $0.isEmpty ? nil : $0 } }
        guard let file = string("file_id") else { throw MCPSession.Failure(message: "Missing file_id.") }
        guard Self.safeID(file) else { throw MCPSession.Failure(message: "Not a Mendeley id: file_id") }
        if let document = string("document_id"), !Self.safeID(document) { throw MCPSession.Failure(message: "Not a Mendeley id: document_id") }
        let files = try whole("/files", string("document_id").map { ["document_id": $0] } ?? ["limit": "500"], accept: Self.fileType)
        guard let item = files.first(where: { $0["id"] as? String == file }) else {
            plan.failed = true
            plan.preview = L("그 파일이 라이브러리에 없어요. 파일 id는 mendeley_document에서 확인해 주세요: ", "No such file in the library; mendeley_document lists a paper's file ids: ") + file
            return
        }
        guard Self.isPDF(item) else {
            plan.failed = true
            plan.preview = L("PDF 첨부만 지울 수 있어요. 이 파일은 PDF가 아니에요: ", "Only attached PDFs can be deleted; this file is not a PDF: ") + (item["file_name"] as? String ?? file)
            return
        }
        guard let document = item["document_id"] as? String, Self.safeID(document) else { throw MCPSession.Failure(message: "Mendeley sent no document for the file.") }
        let line = (try? found("/documents/" + document, ["view": "bib"])).flatMap { $0 }.map(Self.line) ?? document
        let name = item["file_name"] as? String ?? file
        let size = (item["size"] as? NSNumber).map { ByteCountFormatter.string(fromByteCount: $0.int64Value, countStyle: .file) } ?? "?"
        plan.change = .deleteFile(file: file, document: document, name: name, hash: (item["filehash"] as? String)?.lowercased())
        plan.documents[document] = line
        plan.title = L("Mendeley 첨부 파일 영구 삭제", "Delete an attached file in Mendeley for good")
        plan.preview = [L("파일: ", "File: ") + "\(name) (\(size)) · \(file)", L("소속 문서: ", "Document: ") + line,
                        L("변경 전 → 변경 후", "Before → After"),
                        L("• 첨부됨 → 영구 삭제. 복원할 수 없어요.", "• Attached → deleted for good. It cannot be recovered."),
                        L("문서(서지 항목)와 다른 첨부는 라이브러리에 남아요.", "The document (its record) and its other files stay in the library.")].joined(separator: "\n")
        plan.ready = true
    }

    // MARK: Writes

    /// Writes what the plan showed; a plan with nothing to write gives its answer. `still` is asked right before every write
    /// (the chat's own rules). An MCP result. Never on the main thread.
    public func documentApply(_ plan: MendeleyDocumentPlan, still: @escaping () -> String? = { nil }) -> [String: Any] {
        func result(_ lines: [String], error: Bool) -> [String: Any] {
            ["content": [["type": "text", "text": Self.dataNote + lines.joined(separator: "\n")]], "isError": error]
        }
        guard plan.ready, let change = plan.change else { return ["content": [["type": "text", "text": plan.preview]], "isError": plan.failed] }
        guard loginGeneration == plan.generation else { return Self.failure(Self.switched) }
        func send(_ method: WriteMethod, _ path: String, body: Data? = nil, headers: [String: String] = [:]) -> Answer {
            self.send(method: method, path: path, body: body, headers: headers, tool: plan.tool, pin: plan.generation, gate: still)
        }
        func ok(_ answer: Answer) -> Bool { if case .answered(let reply) = answer { return (200...299).contains(reply.status) }; return false }
        func status(_ answer: Answer) -> Int? { if case .answered(let reply) = answer { return reply.status }; return nil }
        // A read that settles or checks a write counts only in the login the plan was read in.
        func read<T>(_ body: () throws -> T) -> T? {
            guard loginGeneration == plan.generation, let value = try? body(), loginGeneration == plan.generation else { return nil }
            return value
        }
        func presence(_ path: String) -> Presence { read { exists(path, accept: Self.documentType) } ?? .unknown(Self.switched) }
        func yes(_ presence: Presence) -> Bool { if case .yes = presence { return true }; return false }
        func no(_ presence: Presence) -> Bool { if case .no = presence { return true }; return false }
        func unknown(_ presence: Presence) -> Bool { if case .unknown = presence { return true }; return false }
        let done = L("완료", "done"), skipped = L("건너뜀: ", "skipped: "), failed = L("실패: ", "failed: "), unclear = L("확인 중: ", "unclear: ")
        let again = L(" 다시 보내기 전에 mendeley_document나 mendeley_trash로 확인해 주세요.", " Check with mendeley_document or mendeley_trash before sending it again.")
        let safe = L(" 다시 시도해도 돼요.", " Trying again is safe.")
        let changed = L(" 카드를 띄운 뒤 바뀌었어요. 다시 호출해서 새 카드로 확인해 주세요.", " It changed after the card was shown; call again for a new card.")

        switch change {
        case .update(let id, let body, let modified):
            let no = L("문서를 고치지 않았어요: ", "The document was not changed: ")
            let elsewhere = L("카드를 띄운 뒤 다른 곳에서 문서가 고쳐졌어요. 다시 호출해서 새 카드로 확인해 주세요.",
                              "The document was changed elsewhere after the card was shown; call again for a new card.")
            // A change seen right away sends nothing; one in the last moment is refused by Mendeley with 412.
            guard let now = read({ try found("/documents/" + id, ["view": "all"]) }) else { return result([no + L("문서를 읽지 못했어요.", "The document could not be read.")], error: true) }
            guard let current = now else { return result([no + L("문서가 라이브러리에 없어요.", "The document is not in the library.") + changed], error: true) }
            guard current["last_modified"] as? String == modified else { return result([no + elsewhere], error: true) }
            // If-Unmodified-Since has whole seconds: an edit later in the second of last_modified would pass it. Read again once
            // that second is over (only a call right after an edit waits; a clock far off waits not at all).
            if let wait = Self.secondLeft(modified, now: SaveLog.clock()) {
                Self.pause(wait)
                guard let again = read({ try found("/documents/" + id, ["view": "all"]) }) else { return result([no + L("문서를 읽지 못했어요.", "The document could not be read.")], error: true) }
                guard again?["last_modified"] as? String == modified else { return result([no + elsewhere], error: true) }
            }
            guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]), let since = Self.httpDate(modified) else {
                return result([no + "The change could not be encoded."], error: true)
            }
            let answer = send(.patch, "/documents/" + id, body: data,
                              headers: ["Content-Type": Self.documentType, "Accept": Self.documentType, "If-Unmodified-Since": since])
            let fields = " (" + body.keys.sorted().joined(separator: ", ") + ")"
            let updated = L("문서를 고쳤어요", "Changed the document") + fields + ": "
            if ok(answer), case .answered(let reply) = answer { return result([updated + (reply.json.map(Self.line) ?? plan.documents[id] ?? id)], error: false) }
            if status(answer) == 412 { return result([no + elsewhere], error: true) }
            if let refused = answer.refused { return result([no + refused], error: true) }
            if let after = read({ try found("/documents/" + id, ["view": "all"]) }) ?? nil, Self.applied(body, to: after) {
                return result([updated + Self.line(after)], error: false)
            }
            return result([(answer.mayLand ? L("문서 고치기: 확인 중: ", "Change document: unclear: ") : no) + answer.lost + (answer.mayLand ? again : safe)], error: true)

        case .trash(let ids), .restore(let ids), .delete(let ids, _):
            var outcomes: [String: String] = [:], gone: [String] = []
            for id in ids {
                let method: WriteMethod, path: String
                switch change {
                case .trash: (method, path) = (.post, "/documents/\(id)/trash")
                case .restore: (method, path) = (.post, "/trash/\(id)/restore")
                case .delete(_, let inTrash): (method, path) = (.delete, inTrash.contains(id) ? "/trash/\(id)" : "/documents/\(id)")
                default: continue
                }
                let removing: Bool = { if case .restore = change { return false }; return true }()
                let answer = send(method, path)
                if ok(answer) { outcomes[id] = done; if removing { gone.append(id) }; continue }
                let missing = status(answer) == 404
                if let refused = answer.refused, !missing { outcomes[id] = failed + refused; continue }
                // Not found, or no answer: where it is now tells.
                let library = presence("/documents/" + id), trash = presence("/trash/" + id)
                switch change {
                case .trash:
                    if yes(trash) && no(library) { outcomes[id] = missing ? skipped + L("이미 휴지통에 있어요", "already in the trash") : done; gone.append(id); continue }
                    if no(trash) && no(library) { outcomes[id] = skipped + L("이미 지워졌어요", "already deleted"); gone.append(id); continue }
                case .restore:
                    if yes(library) { outcomes[id] = missing ? skipped + L("이미 라이브러리에 있어요", "already in the library") : done; continue }
                default:
                    if no(trash) && no(library) { outcomes[id] = missing ? skipped + L("이미 없어요", "already gone") : done; gone.append(id); continue }
                }
                if missing { outcomes[id] = failed + L("있던 곳에 없어요.", "It is no longer where it was.") + changed }
                else if answer.mayLand || unknown(library) || unknown(trash) { outcomes[id] = unclear + answer.lost + again }
                else { outcomes[id] = failed + answer.lost + safe }
            }
            for id in gone { forgetLocal(document: id, files: plan.files[id] ?? []) }
            let header: String
            switch change {
            case .trash: header = L("휴지통으로 보내기:", "Moved to the trash:")
            case .restore: header = L("휴지통에서 복원:", "Restored from the trash:")
            default: header = L("영구 삭제:", "Deleted for good:")
            }
            let all = ids.map { (id: $0, outcome: outcomes[$0] ?? failed) } + plan.decided
            var lines = [header] + all.map { "- " + (plan.documents[$0.id] ?? $0.id) + ": " + $0.outcome }
            if case .trash = change, !gone.isEmpty { lines.append(L("휴지통에서 복원할 수 있어요(mendeley_trash_restore).", "They can be restored from the trash (mendeley_trash_restore).")) }
            return result(lines, error: all.contains { $0.outcome != done && !$0.outcome.hasPrefix(skipped) })

        case .deleteFile(let file, let document, let name, let hash):
            let label = "\(name) (\(file))"
            let answer = send(.delete, "/files/" + file)
            let missing = status(answer) == 404
            var outcome: String
            if ok(answer) { outcome = done }
            else if let refused = answer.refused, !missing { return result([L("파일을 지우지 않았어요: ", "The file was not deleted: ") + label + " — " + refused], error: true) }
            else if let list = read({ try whole("/files", ["document_id": document], accept: Self.fileType) }), !list.contains(where: { $0["id"] as? String == file }) {
                outcome = missing ? skipped + L("이미 없어요", "already gone") : done
            } else {
                return result([(answer.mayLand || !missing ? L("파일 삭제: 확인 중: ", "Delete file: unclear: ") : L("파일을 지우지 않았어요: ", "The file was not deleted: "))
                               + label + " — " + answer.lost + again], error: true)
            }
            forgetLocal(document: document, files: [file], file: (file, hash))
            return result([L("첨부 파일 영구 삭제: ", "Deleted the attached file for good: ") + label + ": " + outcome,
                           L("문서는 라이브러리에 남아 있어요: ", "The document stays in the library: ") + (plan.documents[document] ?? document)], error: false)
        }
    }

    /// An item or file that went: its cached PDFs are deleted and the save progress on it dropped (for a file, only the PDF
    /// step of the saves that sent that file).
    func forgetLocal(document: String, files: [String], file: (id: String, hash: String?)? = nil) {
        let kept = SaveLog.forget(document: document, file: file)
        for id in Set(files + (file == nil ? kept : [])) where Self.safeID(id) {
            try? FileManager.default.removeItem(at: Self.cacheFolder.appendingPathComponent(id + ".pdf"))
        }
    }
}
