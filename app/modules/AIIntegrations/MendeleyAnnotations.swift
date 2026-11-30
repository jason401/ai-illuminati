import Foundation
import PDFKit
import AILocalization

// Mendeley notes and highlights from a chat (tools 4/7): add a document note, highlight a quote in the attached PDF, change
// a note's or highlight's text or color, delete one. The folder tools' shape: `annotationPlan` reads (the document, the PDF,
// the annotations already there) and writes nothing, the app shows it on one card, and `annotationApply` writes only that plan
// through `send`. New notes and highlights are always private. Nothing in the text marks what the AI wrote (the user's notes
// stay clean); the card is where the user sees it. POST /annotations takes no `type`: Mendeley makes a note without positions.
// Positions use the reader's convention (`highlighted`: PDF points from the page's lower left), and a highlight is written only
// when reading its positions back gives the quote.

/// One annotation call, read and ready for the card, or an answer with nothing to write.
public struct MendeleyAnnotationPlan {
    let tool: String
    public internal(set) var title = ""
    public internal(set) var preview = ""    // ready: the card's lines; else the whole answer
    public internal(set) var ready = false   // true: `preview` is what Allow writes
    var failed = false
    var change: Change?
    var document = ""        // the document's line for the answers
    let generation: Int

    enum Change {
        case add(document: String, body: [String: Any], before: Set<String>)   // before: the document's annotation ids when read
        case update(id: String, body: [String: Any], seen: [String: Any])      // seen: the annotation the card was read from
        case delete(id: String, seen: [String: Any])
    }
}

extension Mendeley {
    static let noteAdd = "mendeley_note_add", highlightAdd = "mendeley_highlight_add"
    static let annotationUpdate = "mendeley_annotation_update", annotationDelete = "mendeley_annotation_delete"
    /// The note and highlight writes the app plans, shows on a card and applies.
    public static let annotationTools: Set<String> = [noteAdd, highlightAdd, annotationUpdate, annotationDelete]
    // Mendeley Reference Manager's highlight colors.
    static let colors: [(name: String, rgb: [String: Int])] = [("yellow", ["r": 255, "g": 245, "b": 173]), ("green", ["r": 220, "g": 255, "b": 176]),
                                                              ("blue", ["r": 186, "g": 226, "b": 255]), ("red", ["r": 255, "g": 181, "b": 182]),
                                                              ("purple", ["r": 211, "g": 194, "b": 255])]
    static let noteMost = 20000, quoteMost = 2000

    /// Reads what an annotation call would write; writes nothing. Never on the main thread.
    public func annotationPlan(_ tool: String, _ arguments: [String: Any]) -> MendeleyAnnotationPlan {
        var plan = MendeleyAnnotationPlan(tool: tool, generation: loginGeneration)
        guard Self.annotationTools.contains(tool) else { plan.preview = "Not a Mendeley annotation tool: " + tool; plan.failed = true; return plan }
        guard Self.isOn() else { plan.preview = L("Mendeley가 꺼져 있어요.", "Mendeley is switched off."); plan.failed = true; return plan }
        guard active else { plan.preview = L("Mendeley에 로그인되어 있지 않아요.", "Not signed in to Mendeley."); plan.failed = true; return plan }
        do {
            switch tool {
            case Self.noteAdd: try planNote(&plan, arguments)
            case Self.highlightAdd: try planHighlight(&plan, arguments)
            default: try planChange(&plan, arguments)
            }
        } catch { plan.preview = Self.message(error); plan.failed = true; plan.ready = false }
        return plan
    }

    // MARK: Arguments

    private static func argument(_ arguments: [String: Any], _ key: String) -> String? {
        (arguments[key] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func identifier(_ arguments: [String: Any], _ key: String, required: Bool = true) throws -> String? {
        guard let value = argument(arguments, key) else {
            if required { throw MCPSession.Failure(message: "Missing \(key).") }
            return nil
        }
        guard safeID(value) else { throw MCPSession.Failure(message: "Not a Mendeley id: \(key)") }
        return value
    }

    /// A note's text, trimmed at the ends; "" when given empty, nil when not given.
    static func noteText(_ value: Any?, _ key: String) throws -> String? {
        guard let value, !(value is NSNull) else { return nil }
        guard let text = value as? String else { throw MCPSession.Failure(message: "\(key) must be text.") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= noteMost else { throw MCPSession.Failure(message: L("\(key)가 너무 길어요(최대 \(noteMost)자).", "\(key) is too long (at most \(noteMost) characters).")) }
        return trimmed
    }

    /// A color by name, "#RRGGBB" or {r, g, b} (0–255); nil when not given.
    static func color(_ value: Any?) throws -> [String: Int]? {
        guard let value, !(value is NSNull) else { return nil }
        if let text = value as? String {
            let key = text.trimmingCharacters(in: .whitespaces).lowercased()
            if let named = colors.first(where: { $0.name == key }) { return named.rgb }
            let hex = key.hasPrefix("#") ? String(key.dropFirst()) : key
            if hex.count == 6, hex.allSatisfy(\.isHexDigit), let number = Int(hex, radix: 16) {
                return ["r": number >> 16 & 255, "g": number >> 8 & 255, "b": number & 255]
            }
        } else if let object = value as? [String: Any], Set(object.keys) == ["r", "g", "b"] {
            let parts = ["r", "g", "b"].compactMap { key -> Int? in
                guard let number = object[key] as? NSNumber, !isBool(number), number.doubleValue.rounded() == number.doubleValue,
                      (0...255).contains(number.intValue) else { return nil }
                return number.intValue
            }
            if parts.count == 3 { return ["r": parts[0], "g": parts[1], "b": parts[2]] }
        }
        throw MCPSession.Failure(message: L("color는 yellow, green, blue, red, purple, \"#RRGGBB\" 또는 {r, g, b}(0–255)여야 해요.",
                                            "color must be yellow, green, blue, red, purple, \"#RRGGBB\" or {r, g, b} (0–255)."))
    }

    static func shownColor(_ value: Any?) -> String {
        guard let color = value as? [String: Any], let r = (color["r"] as? NSNumber)?.intValue, let g = (color["g"] as? NSNumber)?.intValue,
              let b = (color["b"] as? NSNumber)?.intValue else { return L("(없음)", "(none)") }
        let name = colors.first { $0.rgb == ["r": r, "g": g, "b": b] }?.name
        return String(format: "#%02X%02X%02X", r, g, b) + (name.map { " (\($0))" } ?? "")
    }

    // MARK: Reads

    /// A record, or nil when Mendeley says 404.
    private func record(_ path: String, _ query: [String: String] = [:], accept: String) throws -> [String: Any]? {
        do { return try get(path, query, accept: accept).json ?? [:] }
        catch let error as MCPSession.Failure where error.message.hasPrefix("Mendeley answered HTTP 404") { return nil }
    }

    private func documentLine(_ id: String) throws -> String {
        guard let document = try record("/documents/" + id, ["view": "bib"], accept: Self.documentType) else {
            throw MCPSession.Failure(message: L("라이브러리에 없는 문서예요: ", "Not a document in the library: ") + id)
        }
        return Self.line(document)
    }

    private func documentAnnotations(_ document: String) throws -> [[String: Any]] {
        try whole("/annotations", ["document_id": document, "limit": "200"], accept: Self.annotationType)
            .filter { ($0["document_id"] as? String ?? document) == document }
    }

    /// Resolve by filehash. For older annotations without a hash, use a PDF only if there is just one.
    func highlightPDF(_ note: [String: Any], document known: String? = nil) -> PDFDocument? {
        guard let document = known ?? note["document_id"] as? String, Self.safeID(document),
              let files = try? whole("/files", ["document_id": document], accept: Self.fileType) else { return nil }
        let pdfs = files.filter(Self.isPDF), chosen: [String: Any]?
        if let hash = (note["filehash"] as? String)?.lowercased(), !hash.isEmpty {
            chosen = pdfs.first { ($0["filehash"] as? String)?.lowercased() == hash }
        } else {
            chosen = pdfs.count == 1 ? pdfs.first : nil
        }
        guard let file = chosen?["id"] as? String else { return nil }
        return try? pdf(document, file: file)
    }

    /// Whether an annotation is the one a POST body makes: a note by its text, a highlight by its file and boxes.
    /// The body's text is plain (only Mendeley's copy may carry markup), so `p < 0.01 and n > 10` stays itself.
    static func made(by body: [String: Any], _ other: [String: Any]) -> Bool {
        let boxes = body["positions"] as? [[String: Any]] ?? [], theirs = other["positions"] as? [[String: Any]] ?? []
        if boxes.isEmpty {
            let text = body["text"] as? String ?? "", stored = other["text"] as? String ?? ""
            return theirs.isEmpty && (stored == text || plain(stored) == text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard (other["filehash"] as? String)?.lowercased() == (body["filehash"] as? String)?.lowercased() else { return false }
        func rect(_ box: [String: Any]) -> [Double] {
            let a = box["top_left"] as? [String: Any] ?? [:], b = box["bottom_right"] as? [String: Any] ?? [:]
            return [(box["page"] as? NSNumber)?.doubleValue ?? 0] + [a["x"], a["y"], b["x"], b["y"]].map { ($0 as? NSNumber)?.doubleValue ?? .nan }
        }
        return boxes.count == theirs.count && zip(boxes, theirs).allSatisfy { mine, other in
            zip(rect(mine), rect(other)).allSatisfy { abs($0 - $1) < 1 }
        }
    }

    // MARK: Note

    private func planNote(_ plan: inout MendeleyAnnotationPlan, _ arguments: [String: Any]) throws {
        let document = try Self.identifier(arguments, "document_id")!
        guard let text = try Self.noteText(arguments["text"], "text"), !text.isEmpty else {
            throw MCPSession.Failure(message: L("노트 내용(text)을 주세요.", "Give the note's text."))
        }
        plan.document = try documentLine(document)
        let existing = try documentAnnotations(document)
        // Private always: no note made here is shown to a group or the public.
        let body: [String: Any] = ["document_id": document, "text": text, "privacy_level": "private"]
        if let same = existing.first(where: { Self.made(by: body, $0) }) {
            plan.preview = Self.dataNote + L("같은 내용의 문서 노트가 이미 있어요(쓰지 않았어요): ", "A document note with the same text is there already (nothing written): ")
                + (same["id"] as? String ?? "?") + "\n" + L("문서: ", "Document: ") + plan.document
            return
        }
        plan.change = .add(document: document, body: body, before: Set(existing.compactMap { $0["id"] as? String }))
        plan.title = L("Mendeley 문서 노트 추가", "Add a Mendeley document note")
        plan.preview = [L("문서: ", "Document: ") + plan.document, L("새 문서 노트(나만 보기):", "New document note (private):"),
                        text.count > 3000 ? String(text.prefix(3000)) + "…" : text].joined(separator: "\n")
        plan.ready = true
    }

    // MARK: Highlight

    struct QuoteHit { let page: Int; let selection: PDFSelection; let context: String }

    /// Where the quote is in the PDF's text: case and spacing ignored (also a space the text layer lacks), one page at a time.
    static func quoteHits(_ pdf: PDFDocument, _ quote: String, page only: Int? = nil, most: Int = 30) -> [QuoteHit] {
        let pattern = quote.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s*")
        guard !pattern.isEmpty, let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        var hits: [QuoteHit] = []
        for index in 0..<pdf.pageCount where only == nil || only == index + 1 {
            guard let page = pdf.page(at: index), let body = page.string else { continue }
            let text = body as NSString
            for match in regex.matches(in: body, range: NSRange(location: 0, length: text.length)) {
                guard hits.count < most, let selection = page.selection(for: match.range) else { continue }
                let start = max(0, match.range.location - 150), end = min(text.length, NSMaxRange(match.range) + 150)
                let around = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
                hits.append(QuoteHit(page: index + 1, selection: selection, context: squeeze(text.substring(with: around))))
            }
        }
        return hits
    }

    /// One box per line of the selection, PDF points from the page's lower left (`highlighted` reads them this way first).
    static func positions(_ selection: PDFSelection, page: PDFPage, number: Int) -> [[String: Any]] {
        func point(_ x: CGFloat, _ y: CGFloat) -> [String: Any] { ["x": (Double(x) * 100).rounded() / 100, "y": (Double(y) * 100).rounded() / 100] }
        return selection.selectionsByLine().compactMap { line -> [String: Any]? in
            let box = line.bounds(for: page)
            guard box.width > 0, box.height > 0 else { return nil }
            return ["page": number, "top_left": point(box.minX, box.maxY), "bottom_right": point(box.maxX, box.minY)]
        }
    }

    /// Text compared without case, spacing or diacritics.
    static func loose(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).filter { !$0.isWhitespace }
    }

    private func planHighlight(_ plan: inout MendeleyAnnotationPlan, _ arguments: [String: Any]) throws {
        func fail(_ text: String) -> MCPSession.Failure { .init(message: text) }
        let document = try Self.identifier(arguments, "document_id")!
        guard let quote = Self.argument(arguments, "quote").map(Self.squeeze), !quote.isEmpty else { throw fail("Missing quote.") }
        guard quote.count <= Self.quoteMost else { throw fail(L("quote가 너무 길어요(최대 \(Self.quoteMost)자).", "quote is too long (at most \(Self.quoteMost) characters).")) }
        var page: Int?
        if let value = arguments["page"], !(value is NSNull) {
            guard let number = value as? NSNumber, !Self.isBool(number), number.doubleValue.rounded() == number.doubleValue, number.intValue >= 1 else {
                throw fail(L("page는 1 이상의 정수여야 해요.", "page must be a whole number from 1."))
            }
            page = number.intValue
        }
        let color = try Self.color(arguments["color"]) ?? Self.colors[0].rgb
        let comment = try Self.noteText(arguments["comment"], "comment") ?? ""
        let file = try Self.identifier(arguments, "file_id", required: false)
        plan.document = try documentLine(document)
        let source = try pdfFile(document, file: file)
        let name = source.file["file_name"] as? String ?? (source.file["id"] as? String ?? "PDF"), hash = Self.sha1(source.data)
        // The boxes belong to these bytes: a download that is not the file Mendeley lists is not marked.
        if let listed = (source.file["filehash"] as? String)?.lowercased(), listed != hash {
            throw fail(L("받은 PDF가 Mendeley에 있는 파일과 달라요(SHA-1). 잠시 뒤 다시 시도해 주세요.", "The downloaded PDF is not the file Mendeley lists (its SHA-1 differs); try again later."))
        }
        if let page, page > source.pdf.pageCount { throw fail(L("PDF는 \(source.pdf.pageCount)쪽이에요.", "The PDF has \(source.pdf.pageCount) pages.")) }

        // Written only when the quote is in exactly one place: else the pages and the text around each hit, to narrow it down.
        let hits = Self.quoteHits(source.pdf, quote, page: page)
        guard hits.count == 1, let hit = hits.first, let pdfPage = source.pdf.page(at: hit.page - 1) else {
            plan.failed = true
            let at = page.map { L(" \($0)쪽에서", " on page \($0)") } ?? ""
            if hits.isEmpty {
                // The first words alone may still show where it is (a hyphen, a ligature or a typo in the quote).
                let words = quote.split(separator: " ").prefix(4).joined(separator: " ")
                let nearby = words == quote ? "" : Self.search(source.pdf, words)
                plan.preview = Self.dataNote + L("PDF\(at) 그 문장을 찾지 못해서 하이라이트하지 않았어요(\(name), \(source.pdf.pageCount)쪽). PDF의 문장 그대로 quote를 주세요.",
                                                 "The quote is not in the PDF's text\(at), so nothing was highlighted (\(name), \(source.pdf.pageCount) pages). Give the quote as the PDF has it.")
                    + (nearby.isEmpty || nearby.hasPrefix("“") ? "" : "\n" + L("앞 단어들이 나오는 곳:", "Where its first words are:") + "\n" + nearby)
            } else {
                plan.preview = Self.dataNote + L("그 문장이 PDF\(at) \(hits.count)\(hits.count == 30 ? "+" : "")곳에 있어서 하이라이트하지 않았어요. page나 더 긴 quote로 하나를 골라 다시 호출해 주세요:",
                                                 "The quote is in \(hits.count)\(hits.count == 30 ? "+" : "") places in the PDF\(at), so nothing was highlighted. Call again with page or a longer quote to pick one:")
                    + "\n" + hits.map { "p.\($0.page): …\($0.context)…" }.joined(separator: "\n")
            }
            return
        }
        let boxes = Self.positions(hit.selection, page: pdfPage, number: hit.page)
        let found = Self.squeeze(hit.selection.string ?? quote)
        // The boxes read back as the reader reads them must give the quote, else the layout is not one this can mark.
        let back = Self.highlighted(["positions": boxes], in: source.pdf)
        guard !boxes.isEmpty, Self.loose(back) == Self.loose(found) else {
            plan.failed = true
            plan.preview = Self.dataNote + L("이 PDF에서는 문장의 위치를 정확히 잡지 못해서 하이라이트하지 않았어요(다시 읽으면: “\(Self.cut(back))”).",
                             "The quote's place in this PDF could not be marked exactly, so nothing was highlighted (read back: “\(Self.cut(back))”).")
            return
        }
        var body: [String: Any] = ["document_id": document, "positions": boxes, "color": color, "filehash": hash, "privacy_level": "private"]
        if !comment.isEmpty { body["text"] = comment }
        let existing = try documentAnnotations(document)
        if let same = existing.first(where: { Self.made(by: body, $0) }) {
            plan.preview = Self.dataNote + L("이 문장은 이미 하이라이트되어 있어요(쓰지 않았어요): ", "This quote is highlighted already (nothing written): ")
                + (same["id"] as? String ?? "?") + " p.\(hit.page) “\(Self.cut(found))”"
            return
        }
        plan.change = .add(document: document, body: body, before: Set(existing.compactMap { $0["id"] as? String }))
        plan.title = L("Mendeley 하이라이트 추가", "Add a Mendeley highlight")
        var lines = [L("문서: ", "Document: ") + plan.document, L("파일: ", "File: ") + name,
                     L("하이라이트(나만 보기), \(hit.page)쪽 \(boxes.count)줄:", "Highlight (private), page \(hit.page), \(boxes.count) line(s):"), "“\(found)”",
                     L("색: ", "Color: ") + Self.shownColor(color)]
        if !comment.isEmpty { lines.append(L("코멘트: ", "Comment: ") + (comment.count > 2000 ? String(comment.prefix(2000)) + "…" : comment)) }
        plan.preview = lines.joined(separator: "\n")
        plan.ready = true
    }

    // MARK: Change or delete

    private func planChange(_ plan: inout MendeleyAnnotationPlan, _ arguments: [String: Any]) throws {
        func fail(_ text: String) -> MCPSession.Failure { .init(message: text) }
        let id = try Self.identifier(arguments, "id")!
        // Checked before any read: a wrong argument costs no request.
        let deleting = plan.tool == Self.annotationDelete
        let text = deleting ? nil : try Self.noteText(arguments["text"], "text"), color = deleting ? nil : try Self.color(arguments["color"])
        guard deleting || text != nil || color != nil else { throw fail(L("text나 color를 주세요.", "Give text or color.")) }
        guard let current = try record("/annotations/" + id, accept: Self.annotationType) else {
            throw fail(L("그 노트·하이라이트가 없어요. id는 mendeley_annotations에서 확인해 주세요: ", "No such note or highlight; mendeley_annotations lists the ids: ") + id)
        }
        let kind = current["type"] as? String ?? ((current["positions"] as? [Any])?.isEmpty == false ? "highlight" : "note")
        let document = current["document_id"] as? String ?? ""
        plan.document = (Self.safeID(document) ? try? documentLine(document) : nil) ?? document
        let shown = Self.annotations([current], pdfFor: { highlightPDF($0) })
        if deleting {
            plan.change = .delete(id: id, seen: current)
            plan.title = kind == "highlight" ? L("Mendeley 하이라이트 영구 삭제", "Delete a Mendeley highlight for good")
                                             : L("Mendeley 노트 영구 삭제", "Delete a Mendeley note for good")
            plan.preview = [L("문서: ", "Document: ") + plan.document, shown, L("변경 전 → 변경 후", "Before → After"),
                            L("• 있음 → 영구 삭제. 복원할 수 없어요.", "• There → deleted for good. It cannot be restored.")].joined(separator: "\n")
            plan.ready = true
            return
        }
        if text == "", kind != "highlight" {
            throw fail(L("노트는 비울 수 없어요. 지우려면 mendeley_annotation_delete를 쓰세요.", "A note cannot be emptied; use mendeley_annotation_delete to remove it."))
        }
        if color != nil, kind != "highlight" { throw fail(L("색은 하이라이트에만 있어요.", "Only a highlight has a color.")) }
        var body: [String: Any] = [:], lines: [String] = []
        if let text, (current["text"] as? String ?? "") != text {
            body["text"] = text
            // Only Mendeley's copy is markup; the new text is shown as it is written.
            let none = L("(없음)", "(none)"), raw = current["text"] as? String ?? "", shownBefore = Self.plain(raw)
            let before = shownBefore == text ? raw : shownBefore, after = text
            lines.append("• text: " + (before.isEmpty ? none : Self.cut(before, 1000)) + " → " + (after.isEmpty ? none : Self.cut(after, 1000)))
        }
        if let color, !Self.same(color, current["color"]) {
            body["color"] = color
            lines.append("• color: " + Self.shownColor(current["color"]) + " → " + Self.shownColor(color))
        }
        guard !body.isEmpty else { plan.preview = Self.dataNote + L("바뀌는 것이 없어요: ", "Nothing changes: ") + shown; return }
        plan.change = .update(id: id, body: body, seen: current)
        plan.title = kind == "highlight" ? L("Mendeley 하이라이트 고치기", "Change a Mendeley highlight") : L("Mendeley 노트 고치기", "Change a Mendeley note")
        plan.preview = ([L("문서: ", "Document: ") + plan.document, shown, L("변경 전 → 변경 후", "Before → After")] + lines
                        + [L("카드가 떠 있는 동안 다른 곳에서 바뀌면 쓰지 않아요.", "If it is changed elsewhere while this card is open, nothing is written.")]).joined(separator: "\n")
        plan.ready = true
    }

    // MARK: Writes

    /// Writes what the plan showed; a plan with nothing to write gives its answer. `still` is asked right before every write
    /// (the chat's own rules). An MCP result. Never on the main thread.
    public func annotationApply(_ plan: MendeleyAnnotationPlan, still: @escaping () -> String? = { nil }) -> [String: Any] {
        func result(_ lines: [String], error: Bool) -> [String: Any] {
            ["content": [["type": "text", "text": Self.dataNote + lines.joined(separator: "\n")]], "isError": error]
        }
        guard plan.ready, let change = plan.change else { return ["content": [["type": "text", "text": plan.preview]], "isError": plan.failed] }
        guard loginGeneration == plan.generation else { return Self.failure(Self.switched) }
        let type = Self.annotationType
        func send(_ method: WriteMethod, _ path: String, body: [String: Any]? = nil) -> Answer {
            let data = body.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
            if body != nil, data == nil { return .notSent("The change could not be encoded.") }
            return self.send(method: method, path: path, body: data, headers: body == nil ? [:] : ["Content-Type": type, "Accept": type],
                             tool: plan.tool, pin: plan.generation, gate: still)
        }
        func ok(_ answer: Answer) -> Bool { if case .answered(let reply) = answer { return (200...299).contains(reply.status) }; return false }
        func status(_ answer: Answer) -> Int? { if case .answered(let reply) = answer { return reply.status }; return nil }
        // A read that settles or checks a write counts only in the login the plan was read in. nil: could not read.
        func read<T>(_ body: () throws -> T) -> T? {
            guard loginGeneration == plan.generation, let value = try? body(), loginGeneration == plan.generation else { return nil }
            return value
        }
        func annotation(_ id: String) -> [String: Any]?? { read { try record("/annotations/" + id, accept: type) } }
        let again = L(" 다시 보내기 전에 mendeley_annotations로 확인해 주세요.", " Check with mendeley_annotations before sending it again.")
        let safe = L(" 다시 시도해도 돼요.", " Trying again is safe.")
        let elsewhere = L("카드를 띄운 뒤 다른 곳에서 바뀌었어요. 다시 호출해서 새 카드로 확인해 주세요.", "It was changed elsewhere after the card was shown; call again for a new card.")
        // What the card showed, compared field by field as JSON.
        func unchanged(_ now: [String: Any], _ seen: [String: Any]) -> Bool {
            ["text", "color", "positions", "privacy_level", "filehash", "last_modified"].allSatisfy { Self.same(now[$0], seen[$0]) }
        }

        switch change {
        case .add(let document, let body, let before):
            let what = body["positions"] == nil ? L("문서 노트", "Document note") : L("하이라이트", "Highlight")
            let no = what + L("를 추가하지 않았어요: ", " not added: ")
            // Looked at again right before the POST: one made meanwhile (another call, another device) is not made twice.
            guard let now = read({ try documentAnnotations(document) }) else { return result([no + L("문서의 노트를 읽지 못했어요.", "The document's notes could not be read.") + safe], error: true) }
            if let same = now.first(where: { Self.made(by: body, $0) }) {
                return result([what + L(": 건너뜀: 이미 있어요 ", ": skipped: there already ") + (same["id"] as? String ?? "")], error: false)
            }
            let answer = send(.post, "/annotations", body: body)
            if ok(answer), case .answered(let reply) = answer, let id = reply.json?["id"] as? String {
                return result([what + L(" 추가: ", " added: ") + id, L("문서: ", "Document: ") + plan.document], error: false)
            }
            if let refused = answer.refused { return result([no + refused], error: true) }
            // No answer, or one without the new id: a new one that matches tells.
            guard let after = read({ try documentAnnotations(document) }) else { return result([what + L(" 추가: 확인 중: ", " added: unclear: ") + answer.lost + again], error: true) }
            if let made = after.first(where: { Self.made(by: body, $0) && !before.contains($0["id"] as? String ?? "") }) {
                return result([what + L(" 추가: ", " added: ") + (made["id"] as? String ?? "?"), L("문서: ", "Document: ") + plan.document], error: false)
            }
            return result([(answer.mayLand ? what + L(" 추가: 확인 중: ", " added: unclear: ") : no) + answer.lost + (answer.mayLand ? again : safe)], error: true)

        case .update(let id, let body, let seen):
            let no = L("고치지 않았어요: ", "Not changed: ")
            guard let now = annotation(id) else { return result([no + L("노트를 읽지 못했어요.", "It could not be read.") + safe], error: true) }
            guard let current = now else { return result([no + L("이미 지워졌어요.", "It was deleted.")], error: true) }
            guard unchanged(current, seen) else { return result([no + elsewhere], error: true) }
            let answer = send(.patch, "/annotations/" + id, body: body)
            let fields = " (" + body.keys.sorted().joined(separator: ", ") + ")"
            if ok(answer) { return result([L("고쳤어요", "Changed") + fields + ": " + id], error: false) }
            if let refused = answer.refused { return result([no + refused], error: true) }
            if let after = annotation(id) ?? nil, body.allSatisfy({ Self.same($0.value, after[$0.key]) }) {
                return result([L("고쳤어요", "Changed") + fields + ": " + id], error: false)
            }
            return result([(answer.mayLand ? L("고치기: 확인 중: ", "Change: unclear: ") : no) + answer.lost + (answer.mayLand ? again : safe)], error: true)

        case .delete(let id, let seen):
            let no = L("지우지 않았어요: ", "Not deleted: ")
            guard let now = annotation(id) else { return result([no + L("노트를 읽지 못했어요.", "It could not be read.") + safe], error: true) }
            guard let current = now else { return result([L("건너뜀: 이미 없어요: ", "skipped: already gone: ") + id], error: false) }
            guard unchanged(current, seen) else { return result([no + elsewhere], error: true) }
            let answer = send(.delete, "/annotations/" + id)
            let deleted = L("영구 삭제: ", "Deleted for good: ") + id
            if ok(answer) { return result([deleted], error: false) }
            let missing = status(answer) == 404
            if let refused = answer.refused, !missing { return result([no + refused], error: true) }
            switch annotation(id) {
            case .some(.none): return result([missing ? L("건너뜀: 이미 없어요: ", "skipped: already gone: ") + id : deleted], error: false)
            case .some(.some): return result([(answer.mayLand ? L("삭제: 확인 중: ", "Delete: unclear: ") : no) + answer.lost + (answer.mayLand ? again : safe)], error: true)
            case .none: return result([L("삭제: 확인 중: ", "Delete: unclear: ") + answer.lost + again], error: true)
            }
        }
    }
}
