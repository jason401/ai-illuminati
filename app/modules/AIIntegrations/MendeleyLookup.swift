import Foundation
import AILocalization

// Putting a chat's PDF into Mendeley, step 2 of 4: the bibliographic record of a paper the library does not have yet, with
// where it came from. Crossref first (the DOI's own record, else a bibliographic search on title and first author), then
// Mendeley's catalog (DOI or arXiv id, then title) when Crossref has nothing: arXiv DOIs are DataCite's, not Crossref's.
// Only a DOI, a title and author names leave the Mac; never the PDF, its text or the user's notes. GET only: nothing is
// written to the library here (step 3 posts `Record.document`).

public struct MendeleyBib: Equatable {
    public enum Origin: String, Equatable { case crossref, catalog, typed }
    public enum Field: String, Equatable, CaseIterable { case title, firstAuthor, year, doi }
    /// The file's value against the record's: `near` is a near title or a year one apart (online and print), `unknown` when
    /// one side has none.
    public enum Agreement: Equatable { case same, near, differs, unknown }
    public struct Author: Equatable {
        public var first: String, last: String
        public init(first: String, last: String) { self.first = first; self.last = last }
    }
    public struct Record: Equatable {
        public var type: String          // Mendeley's document type (journal, conference_proceedings, working_paper, …)
        public var title: String, authors: [Author], year: Int?
        public var source: String?, volume: String?, issue: String?, pages: String?, publisher: String?
        public var doi: String?, arxiv: String?, issn: String?, isbn: String?
        public var origin: Origin
        public var evidence: [String]    // where to check it: the API record, the publisher's page through doi.org
        public var fromCatalog: [String] // fields Crossref left empty and the catalog's record for the same DOI filled
        public var preprintOf: [String], hasPreprint: [String]   // Crossref's version relations (DOIs)
        public var agreement: [Field: Agreement]
        public var pmid: String? = nil        // PubMed's id, when the user's text named it (tools 5/7)
        public var websites: [String] = []    // the user's link and the doi.org address, for a record added without a PDF

        /// What the user typed when nothing was found: nothing is filled in for them.
        public static func typed(title: String, authors: [Author], year: Int?, source: String? = nil, doi: String? = nil) -> Record {
            Record(type: "journal", title: Mendeley.squeeze(title), authors: authors, year: year, source: source, volume: nil, issue: nil,
                   pages: nil, publisher: nil, doi: doi.flatMap(Mendeley.doi), arxiv: nil, issn: nil, isbn: nil, origin: .typed, evidence: [],
                   fromCatalog: [], preprintOf: [], hasPreprint: [], agreement: [:])
        }

        /// The document as POST /documents takes it (type and title required); empty values are left out.
        public var document: [String: Any] {
            var json: [String: Any] = ["type": type, "title": title]
            if !authors.isEmpty {
                json["authors"] = authors.map { $0.first.isEmpty ? ["last_name": $0.last] : ["first_name": $0.first, "last_name": $0.last] }
            }
            if let year { json["year"] = year }
            for (key, value) in [("source", source), ("volume", volume), ("issue", issue), ("pages", pages), ("publisher", publisher)] {
                if let value, !value.isEmpty { json[key] = value }
            }
            var ids: [String: String] = [:]
            for (key, value) in [("doi", doi), ("arxiv", arxiv), ("pmid", pmid), ("issn", issn), ("isbn", isbn)] { if let value, !value.isEmpty { ids[key] = value } }
            if !ids.isEmpty { json["identifiers"] = ids }
            if !websites.isEmpty { json["websites"] = websites }
            return json
        }
    }
    public enum Reason: Equatable {
        case wrongDOI    // the file's DOI names another paper, or no index knows it: perhaps a cited work's DOI
        case similar     // only near titles, another first author or year, or several fits
        case unverified  // one search hit, but the file gives no DOI and no year to be sure
        case versions    // a preprint and its published version: the user says which this PDF is
    }
    public enum Outcome: Equatable {
        case found(Record)                  // the file's DOI record agrees with the file, or one search hit with title, author and year
        case choose(Reason, [Record])       // never taken alone
        case manual(String)                 // every index answered and none has it: the user types the record
        case failed(String)                 // an index could not be asked (network, login): ask again or type
    }
}

extension Mendeley {
    static let crossref = URL(string: "https://api.crossref.org")!
    static let crossrefFields = "DOI,title,author,issued,published-print,published-online,container-title,type,volume,issue,page,publisher,ISSN,ISBN,relation"

    /// The record to register for `paper` (the file's paper, or the user's pick: `MendeleyPDF.paper`). Never on the main thread.
    public func lookup(_ paper: MendeleyPDF.Paper) -> MendeleyBib.Outcome {
        guard Self.isOn() else { return .failed(L("Mendeley가 꺼져 있어요.", "Mendeley is switched off.")) }
        let title = paper.title.map(Self.squeeze).flatMap { $0.isEmpty ? nil : $0 }, author = paper.authors.first.map(Self.squeeze)
        var failures: [String] = []
        func note(_ error: Error) { failures.append((error as? MCPSession.Failure)?.message ?? error.localizedDescription) }
        func rate(_ record: MendeleyBib.Record) -> MendeleyBib.Record { var record = record; record.agreement = Self.agreement(paper, record); return record }

        // A title search on both indexes in turn; nil when one could not be asked and the other had nothing.
        func search() -> [MendeleyBib.Record]? {
            guard let title else { return [] }
            var crossrefDown = false
            do {
                let hits = try crossrefSearch(title: title, author: author).map(rate).filter(Self.related)
                if !hits.isEmpty { return hits }
            } catch { note(error); crossrefDown = true }
            do {
                let hits = try catalogSearch(title: title, author: author).map(rate).filter(Self.related)
                if !hits.isEmpty { return hits }
            } catch { note(error); return nil }
            return crossrefDown ? nil : []
        }
        func failed() -> MendeleyBib.Outcome {
            .failed(L("서지 조회에 실패했어요: ", "The bibliographic lookup failed: ") + Self.unique(failures).joined(separator: " / "))
        }
        // A preprint's offer: it and its published versions (Crossref's relations), the user says which the PDF is.
        func withFinals(_ preprint: MendeleyBib.Record) -> MendeleyBib.Outcome {
            let finals = preprint.preprintOf.prefix(2).compactMap { try? crossrefWork($0) }.map(rate)
            return .choose(.versions, [preprint] + finals)
        }
        let nothing = L("Crossref와 Mendeley 카탈로그 어디에도 없어요. 제목·저자·연도·출처를 직접 확인해 넣어 주세요.",
                        "Neither Crossref nor the Mendeley catalog has it. Check the title, authors, year and source and type them.")

        if let doi = paper.doi.flatMap(Self.doi) {
            // The DOI's own record: Crossref, else the catalog. A failure of both is no answer, never "not found".
            var record: MendeleyBib.Record?
            do { record = try crossrefWork(doi) } catch { note(error) }
            if record == nil {
                do { record = try catalogDOI(doi) } catch { note(error) }
            } else if let found = record, found.authors.isEmpty || found.year == nil || found.source == nil {
                record = (try? catalogDOI(doi)).map { found.filled(from: $0) } ?? found   // the catalog fills what Crossref left empty
            }
            guard let found = record.map(rate) else {
                // One index not asked is no answer: neither "not found" nor a wrong DOI.
                if !failures.isEmpty { return failed() }
                // No index knows this DOI: perhaps misread or a cited work's. The title may still find it, but only as a choice.
                guard let hits = search() else { return failed() }
                return hits.isEmpty ? .manual(nothing) : .choose(.wrongDOI, hits)
            }
            // A near title by another first author is another work too (a comment, a reply, an erratum).
            let title = found.agreement[.title], byline = found.agreement[.firstAuthor]
            if title == .differs || (title != .same && byline == .differs) {
                let others = (search() ?? []).filter { !$0.sameID(as: found) }
                return .choose(.wrongDOI, [found] + others)
            }
            // The catalog's record for an arXiv id is often the published paper's, under its own DOI: the file may be either.
            if found.agreement[.doi] == .differs, let published = found.doi {
                return .choose(.versions, [rate(found.preprint(doi)), (try? crossrefWork(published)).map(rate) ?? found])
            }
            return found.preprintOf.isEmpty ? .found(found) : withFinals(found)
        }

        guard title != nil else { return .manual(L("파일에서 DOI도 제목도 찾지 못했어요. 서지를 직접 넣어 주세요.", "The file shows no DOI and no title. Type the record.")) }
        guard let hits = search() else { return failed() }
        if hits.isEmpty { return failures.isEmpty ? .manual(nothing) : failed() }
        let strong = hits.filter { $0.agreement[.title] == .same && $0.agreement[.firstAuthor] == .same }
        let sure = strong.filter { $0.agreement[.year] == .same }
        if strong.count > 1, strong.contains(where: { !$0.preprintOf.isEmpty || !$0.hasPreprint.isEmpty || $0.type == "working_paper" }) {
            return .choose(.versions, strong)
        }
        // Taken alone only as the one hit, with title, first author and year: same-named works or a second record ask.
        if sure.count == 1, hits.count == 1 {
            return sure[0].preprintOf.isEmpty ? .found(sure[0]) : withFinals(sure[0])
        }
        if strong.count == 1, hits.count == 1, paper.year == nil { return .choose(.unverified, strong) }
        return .choose(.similar, hits)
    }

    /// The library checked again with the chosen record's DOI, title, authors and year (an author's version or preprint
    /// under another DOI is a review, as in step 1; so is a library item under one of the record's version DOIs, whatever
    /// its title). Never on the main thread.
    public func recheck(_ pdf: MendeleyPDF, with record: MendeleyBib.Record) -> MendeleyPDF.Check { recheck(pdf, with: record, files: true) }

    /// `files: false`: a record with no PDF (`MendeleyPDF.bibliographic`), the file list not read.
    func recheck(_ pdf: MendeleyPDF, with record: MendeleyBib.Record, files: Bool) -> MendeleyPDF.Check {
        var pdf = pdf
        let arxiv = record.arxiv.flatMap { Self.doi("10.48550/arxiv." + $0) }, doi = record.doi.flatMap(Self.doi) ?? arxiv
        // "Last, First": lastName keeps a many-word family name or an organisation whole.
        pdf.paper = MendeleyPDF.Paper(title: record.title, authors: record.authors.map { Self.squeeze($0.last + ", " + $0.first) }, year: record.year, doi: doi)
        pdf.settled = true
        guard Self.isOn() else { return .needsReview(.lookupFailed(L("Mendeley가 꺼져 있어요.", "Mendeley is switched off.")), []) }
        let versions = Set((record.preprintOf + record.hasPreprint + [arxiv].compactMap { $0 }).compactMap(Self.doi)).subtracting([doi].compactMap { $0 })
        return compare(pdf, versions: versions, pmid: record.pmid.flatMap(Self.pmidKey), files: files)
    }

    static func related(_ record: MendeleyBib.Record) -> Bool { [.same, .near].contains(record.agreement[.title]) }

    static func agreement(_ paper: MendeleyPDF.Paper, _ record: MendeleyBib.Record) -> [MendeleyBib.Field: MendeleyBib.Agreement] {
        let mine = paper.title.map(titleKey) ?? "", theirs = titleKey(record.title)
        let title: MendeleyBib.Agreement = mine.isEmpty || theirs.isEmpty ? .unknown : mine == theirs ? .same : similar(mine, theirs) ? .near : .differs
        let author = paper.authors.first.map(lastName) ?? "", first = record.authors.first.map { nameKey($0.last) } ?? ""
        let byline: MendeleyBib.Agreement = author.isEmpty || first.isEmpty ? .unknown : author == first ? .same : .differs
        var year = MendeleyBib.Agreement.unknown
        if let a = paper.year, let b = record.year { year = a == b ? .same : abs(a - b) == 1 ? .near : .differs }
        let ours = paper.doi.flatMap(doi), recorded = record.doi ?? record.arxiv.flatMap { doi("10.48550/arxiv." + $0) }
        let doiState: MendeleyBib.Agreement = ours == nil || recorded == nil ? .unknown : ours == recorded ? .same : .differs
        return [.title: title, .firstAuthor: byline, .year: year, .doi: doiState]
    }

    // MARK: Crossref (no login; the DOI or title and author in the address, nothing else)

    func crossrefWork(_ doi: String) throws -> MendeleyBib.Record? {
        guard let path = doi.addingPercentEncoding(withAllowedCharacters: .crossrefPath), let url = URL(string: Self.crossref.absoluteString + "/works/" + path) else { return nil }
        let reply = try crossrefGet(url)
        if reply.status == 404 { return nil }
        guard let message = reply.json?["message"] as? [String: Any] else { throw MCPSession.Failure(message: "Crossref sent no record.") }
        return Self.crossrefRecord(message).flatMap { $0.doi == doi ? $0 : nil }
    }

    func crossrefSearch(title: String, author: String?) throws -> [MendeleyBib.Record] {
        var query = ["query.bibliographic": title]
        if let author, !author.isEmpty { query["query.author"] = author }
        return try crossrefSearch(query)
    }

    /// A whole reference line ("Kim Y, Prieto M. Title. IEEE TUFFC. 2024;71:1-9."), as Crossref's bibliographic query takes it.
    func crossrefSearch(bibliographic line: String) throws -> [MendeleyBib.Record] {
        try crossrefSearch(["query.bibliographic": String(line.prefix(1000))])
    }

    private func crossrefSearch(_ terms: [String: String]) throws -> [MendeleyBib.Record] {
        var address = URLComponents(url: Self.crossref.appendingPathComponent("works"), resolvingAgainstBaseURL: false)!
        let query = terms.merging(["rows": "5", "select": Self.crossrefFields]) { mine, _ in mine }
        address.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let reply = try crossrefGet(address.url!)
        guard let items = (reply.json?["message"] as? [String: Any])?["items"] as? [[String: Any]] else { throw MCPSession.Failure(message: "Crossref sent no list.") }
        return items.compactMap(Self.crossrefRecord)
    }

    /// One GET, asked once more on a failure; 404 is an answer (no such DOI), other errors throw.
    private func crossrefGet(_ url: URL) throws -> MCPHTTP.Reply {
        func once() throws -> MCPHTTP.Reply {
            let reply = try MCPHTTP.send(url, method: "GET", headers: ["Accept": "application/json", "User-Agent": "AI-Illuminati/1 (Mendeley register)"], timeout: 20)
            guard (200...299).contains(reply.status) || reply.status == 404 else { throw MCPSession.Failure(message: "Crossref answered HTTP \(reply.status).") }
            return reply
        }
        do { return try once() } catch { return try once() }
    }

    static func crossrefRecord(_ work: [String: Any]) -> MendeleyBib.Record? {
        func first(_ key: String) -> String? { ((work[key] as? [String])?.first).map(plainTitle).flatMap { $0.isEmpty ? nil : $0 } }
        func text(_ key: String) -> String? { (work[key] as? String).map(squeeze).flatMap { $0.isEmpty ? nil : $0 } }
        guard let title = first("title"), let doi = (work["DOI"] as? String).flatMap(doi) else { return nil }
        let authors = (work["author"] as? [[String: Any]] ?? []).compactMap { person -> MendeleyBib.Author? in
            if let family = person["family"] as? String { return .init(first: squeeze(person["given"] as? String ?? ""), last: squeeze(family)) }
            return (person["name"] as? String).map { .init(first: "", last: squeeze($0)) }   // an organisation
        }
        let year = ["issued", "published-print", "published-online"].lazy.compactMap { key in
            (((work[key] as? [String: Any])?["date-parts"] as? [[Any]])?.first?.first as? NSNumber)?.intValue
        }.first
        let relation = work["relation"] as? [String: Any] ?? [:]
        func related(_ key: String) -> [String] {
            (relation[key] as? [[String: Any]] ?? []).filter { ($0["id-type"] as? String ?? "doi").lowercased() == "doi" }.compactMap { ($0["id"] as? String).flatMap(Self.doi) }
        }
        let types = ["journal-article": "journal", "proceedings-article": "conference_proceedings", "book": "book", "monograph": "book",
                     "edited-book": "book", "book-chapter": "book_section", "posted-content": "working_paper", "report": "report",
                     "dissertation": "thesis", "reference-entry": "encyclopedia_article"]
        return MendeleyBib.Record(type: types[work["type"] as? String ?? ""] ?? "generic", title: title, authors: authors, year: year,
                                  source: first("container-title"), volume: text("volume"), issue: text("issue"), pages: text("page"),
                                  publisher: text("publisher"), doi: doi, arxiv: nil, issn: (work["ISSN"] as? [String])?.first,
                                  isbn: (work["ISBN"] as? [String])?.first, origin: .crossref,
                                  evidence: ["https://api.crossref.org/works/" + doi, "https://doi.org/" + doi], fromCatalog: [],
                                  preprintOf: related("is-preprint-of"), hasPreprint: related("has-preprint"), agreement: [:])
    }

    // Crossref titles may carry JATS/HTML markup (<i>, <sub>).
    static func plainTitle(_ text: String) -> String { squeeze(plain(text)) }

    // MARK: Mendeley's catalog (the user's login, as the library tools)

    func catalogDOI(_ doi: String) throws -> MendeleyBib.Record? {
        let arxiv = doi.hasPrefix("10.48550/arxiv.") ? String(doi.dropFirst("10.48550/arxiv.".count)) : nil
        let query = arxiv.map { ["arxiv": $0, "view": "bib"] } ?? ["doi": doi, "view": "bib"]
        let found = try catalog("/catalog", query).compactMap(Self.catalogRecord)
        // Only the record for this very DOI or arXiv id: the catalog may answer with near ones.
        return found.first { $0.doi == doi || (arxiv != nil && $0.arxiv == arxiv) }
    }

    // The advanced search (title, author); `limit` is in the documented examples.
    func catalogSearch(title: String, author: String?) throws -> [MendeleyBib.Record] {
        var query = ["title": title, "limit": "5", "view": "bib"]
        if let author, !author.isEmpty { query["author"] = author }
        return try catalog("/search/catalog", query).compactMap(Self.catalogRecord)
    }

    private func catalog(_ path: String, _ query: [String: String]) throws -> [[String: Any]] {
        let reply: MCPHTTP.Reply
        do { reply = try get(path, query, accept: Self.documentType) } catch let error as MCPSession.Failure where error.message.hasPrefix("Mendeley answered HTTP 404") {
            return []
        }
        guard let list = (try? JSONSerialization.jsonObject(with: reply.body)) as? [[String: Any]] else { throw MCPSession.Failure(message: "The Mendeley catalog sent no list.") }
        return list
    }

    static func catalogRecord(_ document: [String: Any]) -> MendeleyBib.Record? {
        func text(_ key: String) -> String? { (document[key] as? String).map(squeeze).flatMap { $0.isEmpty ? nil : $0 } }
        guard let title = text("title") else { return nil }
        let ids = document["identifiers"] as? [String: Any] ?? [:]
        let doi = (ids["doi"] as? String).flatMap(doi)
        let arxiv = (ids["arxiv"] as? String).map {
            $0.lowercased().replacingOccurrences(of: "arxiv:", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "v\\d+$", with: "", options: .regularExpression)
        }.flatMap { $0.isEmpty ? nil : $0 }
        let authors = (document["authors"] as? [[String: Any]] ?? []).compactMap { person -> MendeleyBib.Author? in
            (person["last_name"] as? String).map { .init(first: squeeze(person["first_name"] as? String ?? ""), last: squeeze($0)) }
        }
        var evidence = [text("link")].compactMap { $0 }
        if let doi { evidence.append("https://doi.org/" + doi) }
        return MendeleyBib.Record(type: text("type") ?? "generic", title: title, authors: authors, year: (document["year"] as? NSNumber)?.intValue,
                                  source: text("source"), volume: text("volume"), issue: text("issue"), pages: text("pages"), publisher: text("publisher"),
                                  doi: doi, arxiv: arxiv, issn: ids["issn"] as? String, isbn: ids["isbn"] as? String, origin: .catalog,
                                  evidence: evidence, fromCatalog: [], preprintOf: [], hasPreprint: [], agreement: [:],
                                  pmid: (ids["pmid"] as? String).flatMap(pmidKey))
    }
}

private extension MendeleyBib.Record {
    /// The same work by a known identifier; records without one are never taken for each other.
    func sameID(as other: MendeleyBib.Record) -> Bool { (doi != nil && doi == other.doi) || (arxiv != nil && arxiv == other.arxiv) }

    /// The arXiv preprint of the catalog's published record: its title and authors, the arXiv DOI, no journal fields.
    func preprint(_ arxivDOI: String) -> MendeleyBib.Record {
        var record = self
        record.type = "working_paper"; record.doi = arxivDOI; record.preprintOf = [doi].compactMap { $0 }; record.hasPreprint = []
        record.source = nil; record.volume = nil; record.issue = nil; record.pages = nil; record.publisher = nil; record.issn = nil; record.isbn = nil
        record.evidence = (arxiv.map { ["https://arxiv.org/abs/" + $0] } ?? []) + ["https://doi.org/" + arxivDOI]
        return record
    }

    /// Crossref's record with the empty fields the catalog's record for the same DOI has; the names are kept in `fromCatalog`.
    func filled(from other: MendeleyBib.Record) -> MendeleyBib.Record {
        guard other.doi == doi else { return self }
        var record = self
        if authors.isEmpty, !other.authors.isEmpty { record.authors = other.authors; record.fromCatalog.append("authors") }
        if year == nil, let year = other.year { record.year = year; record.fromCatalog.append("year") }
        if source == nil, let source = other.source { record.source = source; record.fromCatalog.append("source") }
        if !record.fromCatalog.isEmpty { record.evidence += other.evidence.filter { !record.evidence.contains($0) } }
        return record
    }
}

private extension CharacterSet {
    // A DOI goes into the path as it is, but for what would end or bend it (?, #, %, spaces).
    static let crossrefPath = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "?#%"))
}
