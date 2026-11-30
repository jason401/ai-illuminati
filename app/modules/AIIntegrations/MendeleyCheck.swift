import Foundation
import AppKit
import PDFKit
import CryptoKit
import AILocalization

// Putting a chat's PDF into Mendeley, step 1 of 4: which paper the picked file is and what the library already has,
// decided before anything is written. The library is read whole (GET /documents and GET /files, every page): the
// documented parameters of GET /documents have no doi or filehash filter, so neither is used, and "not in the library"
// is said only when every page arrived. Reads only, like Mendeley.swift.

/// The PDF the user picked, as far as the file itself says: its SHA-1 (Mendeley's `filehash`) and the paper it seems to be.
public struct MendeleyPDF: Equatable {
    public struct Paper: Equatable {
        public var title: String?, authors: [String], year: Int?, doi: String?
        public init(title: String? = nil, authors: [String] = [], year: Int? = nil, doi: String? = nil) {
            self.title = title; self.authors = authors; self.year = year; self.doi = doi
        }
    }
    /// A library document the answer is about; `line` is id, authors, year, title, source and DOI.
    public struct Match: Equatable { public let document: String, line: String }
    public enum Review: Equatable {
        case identify            // the file does not say which paper it is (a scan, no DOI and no clear title, several DOIs)
        case conflictingDOI      // the same title under another DOI: an author's version and the published one
        case similar             // a near title; the same title with another first author or year, or no year to compare;
                                 // or the document has a DOI the file does not show (perhaps an author's version)
        case multiple            // more than one document fits
        case lookupFailed(String)   // the library could not be read whole, even on a second try
    }
    public enum Check: Equatable {
        case notPDF
        case sameAttachment(Match)        // these very bytes are attached already
        case existingWithoutPDF(Match)
        case existingWithOtherPDF(Match)  // the paper is there with another PDF (another version or copy)
        case newCandidate
        case needsReview(Review, [Match])
    }
    public let sha1: String
    public var paper: Paper
    public let doiChoices: [String]     // no DOI settled: the metadata's and first page's DOIs to pick from
    public let titleChoices: [String]   // the metadata and the first page name different titles
    public let scanned: Bool            // the first page has (almost) no text
    public var settled: Bool            // the file says which paper it is; else the user picks or types it
    var arxivStampDOI: String? = nil     // the arXiv identifier printed with its subject category
    var arxivStampID: String? = nil      // original version, when printed

    /// No file: a record alone (tools 5/7), compared by `recheck` without the file list.
    static let bibliographic = MendeleyPDF(sha1: "", paper: Paper(), doiChoices: [], titleChoices: [], scanned: false, settled: true)
}

extension Mendeley {
    static let lookupMost = 100_000

    /// Reads the picked PDF and compares it with the whole library. `paper`: what the user picked or typed because the
    /// file did not settle it (its fields replace the file's). Never on the main thread.
    public func checkPDF(at file: URL, as paper: MendeleyPDF.Paper? = nil) -> (pdf: MendeleyPDF?, check: MendeleyPDF.Check) {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), var pdf = Self.identify(data) else { return (nil, .notPDF) }
        if let paper {
            // Empty fields keep the file's value; a typed DOI that is no DOI leaves it unsettled rather than ignored.
            let title = Self.squeeze(paper.title ?? ""), authors = paper.authors.map(Self.squeeze).filter { !$0.isEmpty }
            let typed = Self.squeeze(paper.doi ?? ""), doi = Self.doi(typed)
            pdf.paper = MendeleyPDF.Paper(title: title.isEmpty ? pdf.paper.title : title, authors: authors.isEmpty ? pdf.paper.authors : authors,
                                          year: paper.year ?? pdf.paper.year, doi: doi ?? pdf.paper.doi)
            pdf.settled = (typed.isEmpty || doi != nil) && (pdf.paper.doi != nil || (pdf.paper.title != nil && !pdf.paper.authors.isEmpty))
        }
        guard Self.isOn() else { return (pdf, .needsReview(.lookupFailed(L("Mendeley가 꺼져 있어요.", "Mendeley is switched off.")), [])) }
        return (pdf, compare(pdf))
    }

    /// `versions`: other DOIs of the same work (a preprint's, the published one's); a document under one is a conflict.
    /// `pmid`: the record's PubMed id, the same work whatever the DOIs say. `withFiles: false` (a record with no PDF): the
    /// file list is not read and the one same item is answered as `existingWithoutPDF`, whatever is attached to it.
    func compare(_ pdf: MendeleyPDF, versions: Set<String> = [], pmid: String? = nil, files withFiles: Bool = true) -> MendeleyPDF.Check {
        let documents: [[String: Any]], files: [[String: Any]]
        do {
            documents = try whole("/documents", ["view": "client", "limit": "500"], accept: Self.documentType)
            files = withFiles ? try whole("/files", ["limit": "500"], accept: Self.fileType) : []
        } catch { return .needsReview(.lookupFailed((error as? MCPSession.Failure)?.message ?? error.localizedDescription), []) }
        var byID: [String: [String: Any]] = [:]
        for document in documents { if let id = document["id"] as? String { byID[id] = document } }
        func match(_ id: String) -> MendeleyPDF.Match { .init(document: id, line: byID[id].map(Self.line) ?? id) }
        func review(_ why: MendeleyPDF.Review, _ ids: Set<String>) -> MendeleyPDF.Check { .needsReview(why, ids.sorted().map(match)) }

        // The same bytes attached somewhere settle it, whatever the file says about itself.
        let hashed = files.filter { ($0["filehash"] as? String)?.lowercased() == pdf.sha1 }
        let holders = Set(hashed.compactMap { $0["document_id"] as? String })
        if hashed.contains(where: { $0["document_id"] as? String == nil }) || !holders.isSubset(of: byID.keys) {
            return review(.lookupFailed(L("첨부 파일의 문서가 목록에 없어요(휴지통이거나 목록 누락).", "A file's document is not in the list (trash, or the list is short).")), holders)
        }
        func relate(_ document: [String: Any]) -> Relation {
            let relation = Self.relation(pdf.paper, document, pmid: pmid)
            return relation == .unrelated && Self.documentDOI(document).map(versions.contains) == true ? .conflict : relation
        }
        var related: [String: Relation] = [:]
        for (id, document) in byID { let relation = relate(document); if relation != .unrelated { related[id] = relation } }
        // Few candidates: each read again in full, so one short list entry does not decide it.
        if related.count <= 20 {
            for id in related.keys {
                guard Self.safeID(id), let full = try? twice({ () throws -> [String: Any] in
                    let reply = try get("/documents/" + id, ["view": "all"], accept: Self.documentType)
                    guard (200...299).contains(reply.status), let json = reply.json else { throw MCPSession.Failure(message: "HTTP \(reply.status)") }
                    return json
                }) else {
                    return review(.lookupFailed(L("후보 문서를 다시 읽지 못했어요.", "Could not read a candidate again.")), Set(related.keys))
                }
                byID[id] = full
                let relation = relate(full)
                related[id] = relation == .unrelated ? nil : relation
            }
        }
        let candidates = Set(related.keys)
        if !holders.isEmpty {
            if holders.count == 1, let id = holders.first, candidates.isSubset(of: holders) { return .sameAttachment(match(id)) }
            return review(.multiple, holders.union(candidates))
        }
        guard pdf.settled else { return review(.identify, candidates) }
        let same = candidates.filter { related[$0] == .same }
        if same.count > 1 { return review(.multiple, candidates) }
        // A record alone: the one item with its DOI, arXiv id or PMID is the paper, whatever else looks like it.
        if !withFiles, let id = same.first { return .existingWithoutPDF(match(id)) }
        if related.values.contains(.conflict) { return review(.conflictingDOI, candidates) }
        if related.values.contains(.similar) { return review(.similar, candidates) }
        guard let id = same.first else { return .newCandidate }
        if !withFiles { return .existingWithoutPDF(match(id)) }
        var mine = files.filter { $0["document_id"] as? String == id }
        // The document says it has a file the list did not show: its files are asked by document (a documented filter).
        if mine.isEmpty, byID[id]?["file_attached"] as? Bool == true {
            guard Self.safeID(id), let again = try? whole("/files", ["document_id": id], accept: Self.fileType),
                  case let found = again.filter({ $0["document_id"] as? String == id }), !found.isEmpty else {
                return review(.lookupFailed(L("항목에 파일이 있다고 나오는데 파일 목록에 없어요.", "The item says it has a file, but the file list has none.")), [id])
            }
            mine = found
        }
        let attached = mine.filter(Self.isPDF)
        if attached.isEmpty { return .existingWithoutPDF(match(id)) }
        guard attached.allSatisfy({ ($0["filehash"] as? String)?.count == 40 }) else {
            return review(.lookupFailed(L("기존 PDF의 해시가 없어요.", "An attached PDF has no hash.")), [id])
        }
        return .existingWithOtherPDF(match(id))
    }

    /// Every item of a list, following Link rel="next". Throws when a page failed or was no list, a next link came after
    /// an empty page, could not be read or repeated an earlier page, or the items (by id) are fewer than Mendeley-Count
    /// says; the whole list is asked once more first.
    func whole(_ path: String, _ query: [String: String], accept: String) throws -> [[String: Any]] {
        try twice { () throws -> [[String: Any]] in
            var items: [[String: Any]] = [], reply = try get(path, query, accept: accept), seen = Set<URL>()
            let expected = reply.header("Mendeley-Count").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            while true {
                guard (200...299).contains(reply.status), let page = (try? JSONSerialization.jsonObject(with: reply.body)) as? [[String: Any]] else {
                    throw MCPSession.Failure(message: "Mendeley sent a page that is not a list (HTTP \(reply.status)).")
                }
                items += page
                guard items.count <= Self.lookupMost else { throw MCPSession.Failure(message: "The library is larger than \(Self.lookupMost) items.") }
                guard let next = Self.next(reply.header("Link")) else {
                    if (reply.header("Link") ?? "").contains("rel=\"next\"") { throw MCPSession.Failure(message: "Mendeley sent a next link that could not be read.") }
                    break
                }
                guard !page.isEmpty else { throw MCPSession.Failure(message: "Mendeley sent an empty page before the end.") }
                guard seen.insert(next).inserted else { throw MCPSession.Failure(message: "Mendeley sent the same next page twice.") }
                reply = try get(next, accept: accept)
            }
            let ids = Set(items.compactMap { $0["id"] as? String })
            if let expected, ids.count < expected {
                throw MCPSession.Failure(message: "Mendeley listed \(ids.count) of \(expected) items.")
            }
            return items
        }
    }

    private func twice<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch { return try body() }
    }

    static func isPDF(_ file: [String: Any]) -> Bool {
        (file["mime_type"] as? String ?? "").lowercased().contains("pdf") || (file["file_name"] as? String ?? "").lowercased().hasSuffix(".pdf")
    }

    // MARK: One library document against the file

    enum Relation { case same, conflict, similar, unrelated }

    /// The DOI the document stands for: a published DOI wins over its arXiv id, so a preprint is never taken for it.
    static func documentDOI(_ document: [String: Any]) -> String? {
        let ids = document["identifiers"] as? [String: Any] ?? [:]
        let arxiv = (ids["arxiv"] as? String).flatMap { arxivID in
            doi("10.48550/arxiv." + arxivID.lowercased().replacingOccurrences(of: "arxiv:", with: "").trimmingCharacters(in: .whitespaces))
        }
        return (ids["doi"] as? String).flatMap(doi) ?? arxiv
    }

    static func relation(_ paper: MendeleyPDF.Paper, _ document: [String: Any], pmid: String? = nil) -> Relation {
        if let pmid, let listed = (document["identifiers"] as? [String: Any])?["pmid"] as? String, pmidKey(listed) == pmid { return .same }
        let theirs = documentDOI(document)
        let title = (document["title"] as? String).map(titleKey) ?? "", mine = paper.title.map(titleKey) ?? ""
        let sameTitle = !mine.isEmpty && mine == title, nearTitle = !mine.isEmpty && !title.isEmpty && similar(mine, title)
        if let ours = paper.doi, let theirs {
            if ours == theirs { return .same }
            return nearTitle ? .conflict : .unrelated
        }
        // The document has a DOI and the file shows none: perhaps an author's version of it, so never picked alone.
        if theirs != nil { return nearTitle ? .similar : .unrelated }
        // No DOI on the document: title, first author and year, both years known.
        let first = (document["authors"] as? [[String: Any]])?.first.flatMap { $0["last_name"] as? String }.map(nameKey) ?? ""
        let author = paper.authors.first.map(lastName) ?? ""
        let year = (document["year"] as? NSNumber)?.intValue
        if sameTitle, !author.isEmpty, author == first, let year, paper.year == year { return .same }
        return nearTitle ? .similar : .unrelated
    }

    /// A PubMed id in its compared form: the digits, no leading zeros.
    static func pmidKey(_ text: String) -> String? {
        let digits = text.lowercased().replacingOccurrences(of: "^\\s*pmid\\s*:?\\s*", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        guard (1...9).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let kept = digits.drop { $0 == "0" }
        return kept.isEmpty ? nil : String(kept)
    }

    static func titleKey(_ title: String) -> String {
        title.precomposedStringWithCompatibilityMapping.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "[^\\p{L}\\p{N}]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    static func nameKey(_ name: String) -> String { titleKey(name).replacingOccurrences(of: " ", with: "") }

    static func lastName(_ name: String) -> String {
        let name = squeeze(name)
        if let comma = name.firstIndex(of: ",") { return nameKey(String(name[..<comma])) }
        return nameKey(name.split(separator: " ").last.map(String.init) ?? name)
    }

    /// Near titles: one inside the other, or most words shared.
    static func similar(_ a: String, _ b: String) -> Bool {
        if a == b || (min(a.count, b.count) >= 20 && (a.contains(b) || b.contains(a))) { return true }
        let x = Set(a.split(separator: " ")), y = Set(b.split(separator: " "))
        return !x.isEmpty && !y.isEmpty && Double(x.intersection(y).count) / Double(x.union(y).count) >= 0.6
    }

    // MARK: What the file says

    static let doiPattern = "10\\.\\d{4,9}/[-._;()/:A-Za-z0-9]+"

    /// One DOI in its compared form: lower case, no resolver or "doi:" prefix, no trailing punctuation, no arXiv version.
    static func doi(_ text: String) -> String? {
        let text = (text.removingPercentEncoding ?? text).lowercased()
        guard let range = text.range(of: doiPattern, options: .regularExpression) else { return nil }
        var found = String(text[range])
        while let last = found.last, ".,;:".contains(last) || (last == ")" && found.filter({ $0 == "(" }).count < found.filter({ $0 == ")" }).count) {
            found.removeLast()
        }
        if found.hasPrefix("10.48550/arxiv.") { found = found.replacingOccurrences(of: "v\\d+$", with: "", options: .regularExpression) }
        return found.hasSuffix("/") ? nil : found
    }

    static func identify(_ data: Data) -> MendeleyPDF? {
        guard data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil, let document = PDFDocument(data: data), document.pageCount > 0 else { return nil }
        let sha1 = Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
        var info: [String: String] = [:]
        for (key, value) in document.documentAttributes ?? [:] {
            guard let value = value as? String else { continue }
            info[(key.base as? PDFDocumentAttribute)?.rawValue ?? "\(key.base)"] = squeeze(value)
        }
        let page = document.isLocked ? nil : document.page(at: 0)
        let text = page?.string ?? ""
        let scanned = text.filter(\.isLetter).count < 40

        // DOIs: the file's own metadata (XMP, a DOI key, the Subject publishers fill), then a labelled one on the first
        // page. Later pages are never read for it: their DOIs are references.
        var metadata = xmpDOIs(data) + info.filter { $0.key.lowercased().hasSuffix("doi") }.values.compactMap(doi)
        if let subject = info["Subject"] { metadata += found(subject) }
        metadata = unique(metadata)
        var (labelled, bare) = pageDOIs(text)
        // arXiv's own stamp ("arXiv:2401.01234v2 [physics.app-ph] 3 Jan 2024") names the preprint; a cited arXiv id has no category.
        var stampDOI: String?, stampID: String?
        if let hit = text.range(of: "arxiv:\\s*(?:[a-z][a-z.-]*/\\d{7}|\\d{4}\\.\\d{4,5})(?:v\\d+)?\\s*\\[[a-z.-]+\\]", options: [.regularExpression, .caseInsensitive]),
           let id = doi("10.48550/arxiv." + String(text[hit]).lowercased().replacingOccurrences(of: "^arxiv:\\s*|\\s*\\[.*$", with: "", options: .regularExpression)) {
            stampDOI = id
            stampID = PaperFetch.arxivID(String(text[hit]))?.lowercased()
            labelled = unique(labelled + [id]); bare.removeAll { $0 == id }
        }
        var chosen: String?, choices: [String] = []
        if metadata.count == 1, labelled.isEmpty || labelled.contains(metadata[0]) { chosen = metadata[0] }
        else if !metadata.isEmpty { choices = unique(metadata + labelled) }
        else if labelled.count == 1 { chosen = labelled[0] }
        else if !labelled.isEmpty { choices = labelled }
        else { choices = bare }   // an unlabelled DOI on the first page may be a cited work: the user confirms it

        let lines = Self.lines(page)
        let (pageTitle, after) = Self.title(lines)
        let metaTitle = usableTitle(info["Title"])
        var title: String?, titleChoices: [String] = []
        switch (metaTitle, pageTitle) {
        case let (meta?, shown?): title = shown; if !similar(titleKey(meta), titleKey(shown)) { titleChoices = [shown, meta] }
        case let (meta, shown): title = shown ?? meta
        }
        var authors = metaAuthors(info["Author"])
        if authors.isEmpty, let after, after < lines.count { authors = people(lines[after].text) }
        let paper = MendeleyPDF.Paper(title: title, authors: authors, year: year(text), doi: chosen)
        let settled = !scanned && (chosen != nil || (choices.isEmpty && title != nil && titleChoices.isEmpty && !authors.isEmpty))
        return MendeleyPDF(sha1: sha1, paper: paper, doiChoices: chosen == nil ? choices : [], titleChoices: titleChoices,
                          scanned: scanned, settled: settled, arxivStampDOI: stampDOI, arxivStampID: stampID)
    }

    static func unique(_ list: [String]) -> [String] { var seen = Set<String>(); return list.filter { seen.insert($0).inserted } }

    static func found(_ text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: doiPattern)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).flatMap { doi(String(text[$0])) } }
    }

    // The catalog's Metadata stream, decoded (Quartz and most publishers compress it): prism:doi, pdfx:doi, crossmark:DOI, dc:identifier.
    static func xmpDOIs(_ data: Data) -> [String] {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider), let catalog = document.catalog else { return [] }
        var stream: CGPDFStreamRef?, format = CGPDFDataFormat.raw
        guard CGPDFDictionaryGetStream(catalog, "Metadata", &stream), let stream, let bytes = CGPDFStreamCopyData(stream, &format), format == .raw else { return [] }
        let xmp = String(decoding: bytes as Data, as: UTF8.self)
        let regex = try! NSRegularExpression(pattern: "(?is)(?:prism:doi|pdfx:doi|crossmark:doi|dc:identifier)\\s*=\\s*\"([^\"]*)\"|<(?:prism:doi|pdfx:doi|crossmark:doi)\\b[^>]*>([^<]*)<|<dc:identifier\\b[^>]*>(.*?)</dc:identifier>")
        return regex.matches(in: xmp, range: NSRange(xmp.startIndex..., in: xmp)).flatMap { hit in
            (1...3).compactMap { Range(hit.range(at: $0), in: xmp).map { String(xmp[$0]) } }.flatMap(found)
        }
    }

    /// The first page's DOIs: "labelled" ones follow DOI, doi.org/ or Digital Object Identifier, not inside brackets or
    /// after "see"/"available at" and the like (a cited work or data set). Lines after a references heading and numbered
    /// reference or footnote lines are skipped.
    static func pageDOIs(_ text: String) -> (labelled: [String], bare: [String]) {
        // A DOI broken at the line end goes on with one lower-case or digit token alone on the next line, not "0041-624X/© 2024".
        let text = text.replacingOccurrences(of: "(10\\.\\d{4,9}/\\S*[./_-])[ \\t]*\\n[ \\t]*(?=[a-z0-9][-._;()a-z0-9]*[ \\t]*(?:\\n|$))", with: "$1", options: .regularExpression)
        let regex = try! NSRegularExpression(pattern: doiPattern)
        var labelled: [String] = [], bare: [String] = []
        for line in text.components(separatedBy: .newlines) {
            if line.range(of: "^\\s*((\\d{1,2}|[ivx]{1,5})\\.?\\s+)?(references|bibliography|literature cited|works cited)\\s*:?\\s*$",
                          options: [.regularExpression, .caseInsensitive]) != nil { break }
            if line.range(of: "^\\s*(\\[\\d{1,3}\\]|\\d{1,3}\\.\\s)", options: .regularExpression) != nil { continue }
            for hit in regex.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                guard let range = Range(hit.range, in: line), let value = doi(String(line[range])) else { continue }
                let before = String(line[..<range.lowerBound].suffix(32)).lowercased()
                let label = before.range(of: "(doi\\s*:?|doi\\.org/|digital object identifier\\s*:?)\\s*$", options: .regularExpression) != nil
                let lead = String(line[..<range.lowerBound]).lowercased()
                let cited = lead.filter { $0 == "(" || $0 == "[" }.count > lead.filter { $0 == ")" || $0 == "]" }.count
                    || lead.range(of: "\\b(see|cf\\.|available (at|from)|data|dataset|code|software|repository)\\b", options: .regularExpression) != nil
                if label && !cited { labelled.append(value) } else { bare.append(value) }
            }
        }
        let tagged = unique(labelled)
        return (tagged, unique(bare).filter { !tagged.contains($0) })
    }

    static func lines(_ page: PDFPage?) -> [(text: String, size: CGFloat)] {
        guard let string = page?.attributedString else { return [] }
        var out: [(text: String, size: CGFloat)] = []
        let whole = string.string as NSString
        whole.enumerateSubstrings(in: NSRange(location: 0, length: whole.length), options: .byLines) { line, range, _, _ in
            var size: CGFloat = 0
            string.enumerateAttribute(.font, in: range) { font, _, _ in size = max(size, (font as? NSFont)?.pointSize ?? 0) }
            let text = squeeze(line ?? "")
            if !text.isEmpty { out.append((text, size)) }
        }
        return out
    }

    /// The first page's title: the run of lines in the largest type near the top, if clearly larger than the body.
    /// Also the index of the line after it (often the authors).
    static func title(_ lines: [(text: String, size: CGFloat)]) -> (String?, Int?) {
        func words(_ text: String) -> Int { text.split(separator: " ").filter { $0.contains { $0.isLetter } }.count }
        let sizes = lines.map(\.size).filter { $0 > 0 }.sorted()
        guard !sizes.isEmpty else { return (nil, nil) }
        // Two words at least, so a large one-word masthead ("NATURE", "ARTICLE") is not taken for the title.
        let body = sizes[sizes.count / 2], top = lines.prefix(40).filter { words($0.text) >= 2 }.map(\.size).max() ?? 0
        guard top >= body * 1.2, let start = lines.prefix(40).firstIndex(where: { $0.size >= top - 0.5 && words($0.text) >= 2 }) else { return (nil, nil) }
        var end = start
        while end + 1 < lines.count, lines[end + 1].size >= top - 0.5 { end += 1 }
        var title = ""
        for line in lines[start...end] {
            title = title.hasSuffix("-") ? String(title.dropLast()) + line.text : (title.isEmpty ? line.text : title + " " + line.text)
        }
        return words(title) >= 2 ? (title, end + 1) : (nil, nil)
    }

    static func usableTitle(_ title: String?) -> String? {
        guard let title, title.count >= 8, title.contains(" ") else { return nil }
        let lower = title.lowercased()
        if [".pdf", ".doc", ".docx", ".tex", ".dvi", ".ps"].contains(where: lower.hasSuffix) || lower.hasPrefix("microsoft word")
            || lower.hasPrefix("untitled") || (title.count < 60 && doi(title) != nil) { return nil }
        return title
    }

    static func metaAuthors(_ raw: String?) -> [String] {
        guard let raw, raw.count >= 3, !raw.contains("@"), !raw.contains(where: \.isNumber),
              !["administrator", "admin", "user", "owner", "author", "unknown"].contains(raw.lowercased()) else { return [] }
        if raw.contains(";") { return raw.split(separator: ";").map { squeeze(String($0)) }.filter { !$0.isEmpty } }
        let parts = raw.components(separatedBy: ",").flatMap { $0.components(separatedBy: " and ") }.flatMap { $0.components(separatedBy: "&") }
            .map(squeeze).filter { !$0.isEmpty }
        if parts.allSatisfy({ $0.split(separator: " ").count >= 2 }) { return parts }
        return parts.count == 2 ? [raw] : parts   // "Kim, Younghun"
    }

    /// An authors line under the title: names of 2-5 words each, affiliation marks dropped.
    static func people(_ line: String) -> [String] {
        let clean = line.filter { !"0123456789*†‡§¶∗".contains($0) }
        let parts = clean.replacingOccurrences(of: "\\s*(,|;|&|\\band\\b)\\s*", with: "|", options: .regularExpression)
            .split(separator: "|").map { squeeze(String($0)) }.filter { !$0.isEmpty }
        let named = parts.allSatisfy { part in
            let words = part.split(separator: " ")
            return (2...5).contains(words.count) && words.first?.first?.isUppercase == true && words.last?.first?.isUppercase == true
                && !["university", "department", "institute", "abstract", "school", "laboratory"].contains { part.lowercased().contains($0) }
        }
        return !parts.isEmpty && named ? parts : []
    }

    /// The year the first page says it was published (or its copyright); never the file's creation date.
    static func year(_ text: String) -> Int? {
        let now = Calendar(identifier: .gregorian).component(.year, from: Date())
        for pattern in ["(?i)(?:published|available online|first published)[^\\n]{0,60}?\\b((?:19|20)\\d{2})\\b",
                        "(?i)(?:©|\\(c\\)|copyright)\\s*(?:by\\s*)?((?:19|20)\\d{2})\\b"] {
            let regex = try! NSRegularExpression(pattern: pattern)
            if let hit = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(hit.range(at: 1), in: text),
               let year = Int(text[range]), (1900...now + 1).contains(year) { return year }
        }
        return nil
    }
}
