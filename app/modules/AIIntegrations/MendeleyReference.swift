import Foundation
import AILocalization

// Adding a paper from a DOI, a link or a reference line (tools 5/7), with its free PDF when there is one (7/7). The text is
// read for a DOI, an arXiv id, a PubMed or PMC id; a publisher's link by its page's citation tags
// (PaperFetch.meta); a reference line goes to Crossref's bibliographic search. The record comes from step 2's lookup and the
// library is compared without the file list (identifiers first, then title, first author and year). For a paper not in the
// library, or in it with no PDF, the open-access indexes' addresses are fetched in order into the chat's own folder
// (PaperFetch) and checked by the PDF reader until one matches the paper or its preprint. If none match, the preview says why.
// After the user's card, `register`
// sends POST /documents and POST /files (MendeleyTools). What leaves the Mac: the identifier, a reference line for the
// search, titles and names, as in step 2, and the requests for the free PDF (PaperFetch).

/// What one Allow would add for the user's text, or why there is nothing to allow yet.
public struct MendeleyReferencePlan: Equatable {
    public let input: String
    /// The paper the text names ("doi:…", "arxiv:…", "pmid:…", "pmc:…", "url:…", "ref:…"); the chat binds the save id to it.
    public internal(set) var key = ""
    public internal(set) var stage: MendeleyPlan.Stage = .stopped("")
    public internal(set) var save: MendeleySave?
    public internal(set) var preview = ""
    /// The fields POST /documents carries: the report says these, not what Mendeley may fill in on its side afterwards.
    public internal(set) var sent: [String] = []
    /// The free PDF the save attaches (in the chat folder's downloads/mendeley) and its bytes' SHA-1; nil: the record only.
    public internal(set) var file: URL?
    public internal(set) var sha1: String?
    let generation: Int
}

extension Mendeley {
    public static let referenceCheckTool = "mendeley_reference_check", referenceAddTool = "mendeley_reference_add"

    /// What the user's text names before any lookup.
    struct Named: Equatable {
        var doi: String?, arxiv: String?, pmid: String?, pmcid: String?, link: String?, line: String?
        var arxivVersion: String?
        var isEmpty: Bool { doi == nil && arxiv == nil && pmid == nil && pmcid == nil && link == nil && (line ?? "").isEmpty }
        var key: String {
            if let doi { return "doi:" + doi }
            if let arxiv { return "arxiv:" + arxiv }
            if let pmid { return "pmid:" + pmid }
            if let pmcid { return "pmc:" + pmcid }
            if let link { return "url:" + link.lowercased() }
            return "ref:" + Mendeley.titleKey(line ?? "")
        }
    }

    static func named(_ input: String) -> Named {
        let text = squeeze(input)
        var named = Named()
        if !text.contains(" "), let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil { named.link = text }
        func first(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let hit = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(hit.range(at: 1), in: text) else { return nil }
            return String(text[range]).lowercased()
        }
        // Keep the requested version for retrieval, and the base identifier for library deduplication.
        let versioned = "((?:[a-z][a-z.-]*/\\d{7}|\\d{4}\\.\\d{4,5})(?:v\\d+)?)"
        let reference = named.link.flatMap(URL.init(string:)).flatMap { PaperFetch.isArxiv($0) ? $0 : nil }
        let id = (reference != nil ? first("arxiv\\.org/(?:abs|pdf|html)/" + versioned) : nil)
            ?? first("\\barxiv\\s*:\\s*" + versioned) ?? first("10\\.48550/arxiv\\." + versioned)
            ?? first("^" + versioned + "$")
        named.arxiv = id?.replacingOccurrences(of: "v\\d+$", with: "", options: .regularExpression)
        if id != named.arxiv { named.arxivVersion = id }
        if named.arxiv == nil, var found = doi(text) {
            // A publisher's address goes on after the DOI with the page's view ("/full", "/abstract", "/pdf").
            // A DOI resolver's path is the DOI itself, kept whole.
            if let link = named.link, URL(string: link)?.host.map({ !["doi.org", "dx.doi.org", "www.doi.org"].contains($0.lowercased()) }) == true {
                while let tail = found.range(of: "/(full|abstract|pdf|epdf|epub|pdfdirect|html|meta|metrics|figures|references|citedby|suppl|summary|fulltext|info|download)$",
                                             options: .regularExpression) { found.removeSubrange(tail) }
            }
            named.doi = found
        }
        named.pmid = (first("pubmed\\.ncbi\\.nlm\\.nih\\.gov/(\\d{1,9})") ?? first("\\bpmid\\s*:?\\s*(\\d{1,9})\\b") ?? first("^(\\d{1,9})$")).flatMap(pmidKey)
        named.pmcid = first("\\b(pmc\\d{4,9})\\b").map { $0.uppercased() }
        if named.doi == nil, named.arxiv == nil, named.pmid == nil, named.pmcid == nil, named.link == nil { named.line = text }
        return named
    }

    /// One paper's progress key for a reference save: DOI, arXiv id, PMID, else title, year and first author.
    static func referenceKey(_ record: MendeleyBib.Record) -> String {
        if let doi = record.doi.flatMap(doi) { return "doi:" + doi }
        if let arxiv = record.arxiv?.lowercased(), !arxiv.isEmpty { return "arxiv:" + arxiv }
        if let pmid = record.pmid.flatMap(pmidKey) { return "pmid:" + pmid }
        return referenceTitleKey(record) + "|" + (record.authors.first.map { nameKey($0.last) } ?? "")
    }

    static func referenceTitleKey(_ record: MendeleyBib.Record) -> String {
        return "title:" + titleKey(record.title) + "|" + (record.year.map(String.init) ?? "")
    }

    enum Pick: Equatable { case record(MendeleyBib.Record), item(MendeleyPDF.Match), new(MendeleyBib.Record) }
    private static let pickLock = NSLock()
    private static var picks: [String: [Pick]] = [:]   // by scope, login and the named paper: the list shown there

    /// The plan for the user's text; `ask` carries a number from the last list, or the title, authors and year the user
    /// confirmed. Never on the main thread.
    /// `folder`: the chat's own folder, where a free PDF is fetched to (downloads/mendeley); nil fetches none (the record only).
    public func referencePlan(_ input: String, _ ask: MendeleyAsk = MendeleyAsk(), folder: URL? = nil) -> MendeleyReferencePlan {
        var named = Self.named(input)
        var plan = MendeleyReferencePlan(input: input, generation: loginGeneration)
        var lines: [String] = [], onlyPDF = false
        func finish(_ stage: MendeleyPlan.Stage, _ more: [String] = []) -> MendeleyReferencePlan {
            plan.stage = stage
            let result: String
            switch stage {
            case .stored: result = L("있음", "in the library")
            case .ready where onlyPDF: result = L("있음 (PDF 없음) — 무료 PDF를 붙일 수 있어요", "in the library (no PDF) — the free PDF can be attached")
            case .ready: result = L("없음 — 등록할 수 있어요", "not in the library — it can be added")
            case .choose: result = L("선택 필요", "choice needed")
            case .type: result = L("입력 필요", "input needed")
            case .stopped(let why): result = L("확인하지 못했어요 — ", "not checked — ") + why
            }
            plan.preview = ([L("입력: ", "Input: ") + String(Self.squeeze(input).prefix(300)), L("결과: ", "Result: ") + result] + lines + more)
                .joined(separator: "\n")
            return plan
        }
        let typed = ask.paper.flatMap { paper -> MendeleyPDF.Paper? in
            let title = Self.squeeze(paper.title ?? ""), doi = Self.squeeze(paper.doi ?? "")
            let typed = MendeleyPDF.Paper(title: title.isEmpty ? nil : title, authors: paper.authors.map(Self.squeeze).filter { !$0.isEmpty },
                                          year: paper.year, doi: doi.isEmpty ? nil : doi)
            return typed == MendeleyPDF.Paper() ? nil : typed
        }
        plan.key = named.isEmpty ? "ref:" + Self.titleKey(typed?.title ?? "") : named.key
        guard Self.isOn() else { return finish(.stopped(L("Mendeley가 꺼져 있어요.", "Mendeley is switched off."))) }
        guard active else { return finish(.stopped(L("Mendeley에 로그인되어 있지 않아요.", "Not signed in to Mendeley."))) }
        // A free PDF only for a chat that may add it, and while saving PDFs is not blocked either.
        let into = Self.saves(Self.referenceAddTool) && Self.saves(Self.saveTool) ? folder : nil
        let noPDF = folder == nil ? L("이 채팅에는 PDF를 받을 채팅 폴더가 없어요.", "This chat has no chat folder to fetch a PDF into.")
            : L("PDF 저장(mendeley_save_pdf)이나 서지 등록이 차단돼 있어요.", "Saving PDFs (mendeley_save_pdf) or adding records is blocked.")
        // A publisher's link: its page's citation tags name the DOI (and maybe the PDF). A DOI read from the address is only a
        // guess there (a view or "/download" may follow it), so the page's own goes first and the address's is kept when the
        // page cannot be read. A DOI resolver's address is the DOI itself.
        var page: LandingMeta?, pageWhy: String?, early: (file: URL, sha1: String, source: URL)?
        var earlyPaper: MendeleyPDF.Paper?
        if let link = named.link, named.arxiv == nil, named.pmid == nil, named.pmcid == nil, let url = URL(string: link),
           named.doi == nil || !["doi.org", "dx.doi.org", "www.doi.org"].contains(url.host?.lowercased() ?? "") {
            switch PaperFetch.meta(url) {
            case .failure(let failure): page = LandingMeta(); pageWhy = Self.fetchReason(failure)
            case .success(let meta):
                page = meta
                var doi = meta.doi.flatMap(Self.doi) ?? named.doi
                // A direct PDF can identify the paper by DOI or by its title, first author and year.
                if doi == nil, meta.pdfURL == url, let into, case .success(let got) = PaperFetch.download(url, into: into) {
                    early = got
                    earlyPaper = (try? Data(contentsOf: got.file)).flatMap(Self.identify).flatMap { $0.settled ? $0.paper : nil }
                    doi = earlyPaper?.doi
                }
                if let doi, doi.hasPrefix("10.48550/arxiv.") { named.arxiv = String(doi.dropFirst("10.48550/arxiv.".count)); named.doi = nil } else { named.doi = doi }
            }
            plan.key = named.key
        }
        guard !named.isEmpty || typed?.title != nil || typed?.doi != nil else {
            return finish(.type, [L("DOI·링크·PMID나 참고문헌 한 줄을 넣어 주세요.", "Give a DOI, a link, a PMID or one reference line.")])
        }
        let pickKey = "\(ask.scope)|\(plan.generation)|\(plan.key)|\(named.arxivVersion ?? "")"
        func offer(_ why: String, _ list: [Pick]) -> MendeleyReferencePlan {
            Self.pickLock.locked {
                if Self.picks.count > 200 { Self.picks = [:] }
                Self.picks[pickKey] = list
            }
            var more = [why]
            for (n, item) in list.enumerated() {
                switch item {
                case .record(let record): more.append("\(n + 1). " + L("논문: ", "Paper: ") + Self.recordLine(record))
                case .item(let match): more.append("\(n + 1). " + L("라이브러리 항목: ", "Library item: ") + match.line)
                case .new(let record): more.append("\(n + 1). " + L("위와 다른 논문, 새 항목으로 등록: ", "Another paper, add it as a new item: ") + Self.recordLine(record))
                }
            }
            return finish(.choose, more)
        }
        func type(_ why: String) -> MendeleyReferencePlan {
            finish(.type, [why, L("제목·저자·연도(있으면 DOI·출처)를 확인해서 알려 주세요.", "Please check and give the title, authors and year (and DOI and source if known).")])
        }

        // A number picks from the list this chat was shown last for this text; without one (or a stale one) it is looked up anew.
        var pmid = named.pmid, pmidDOI: String?
        var record: MendeleyBib.Record?, existing: MendeleyPDF.Match?, beside = false
        let picked = ask.choice.flatMap { n in Self.pickLock.locked { Self.picks[pickKey] }.flatMap { n >= 1 && n <= $0.count ? $0[n - 1] : nil } }
        switch picked {
        case .record(let chosen)?: record = chosen   // dressed when the list was made
        case .item(let match)?: existing = match
        case .new(let chosen)?: record = chosen; beside = true
        case nil:
            switch resolve(named, typed, page: page, pageWhy: pageWhy, pdfPaper: earlyPaper, pmid: &pmid, doi: &pmidDOI) {
            case .found(let found): record = Self.dressed(found, named, pmid: pmid)
            case .choose(let why, let list):
                // The PubMed id goes only onto the candidate with the DOI PubMed gave: another paper never gets it.
                return offer(Self.referenceReason(why), list.map { candidate in
                    let own = pmidDOI != nil && candidate.doi.flatMap(Self.doi) == pmidDOI
                    return .record(Self.dressed(candidate, named, pmid: own ? pmid : nil))
                })
            case .failed(let why): return finish(.stopped(why))
            case .manual(let why):
                guard let typed, let title = typed.title, !typed.authors.isEmpty else { return type(why) }
                record = Self.dressed(.typed(title: title, authors: typed.authors.map(Self.author), year: typed.year, source: ask.source, doi: typed.doi ?? named.doi),
                                      named, pmid: pmid)
            }
        }

        // The library: the same DOI, arXiv id or PMID, else title, first author and year; a similar item is the user's pick.
        if existing == nil, let record {
            switch recheck(.bibliographic, with: record, files: false) {
            case .existingWithoutPDF(let match), .existingWithOtherPDF(let match), .sameAttachment(let match): existing = match
            case .newCandidate, .notPDF: break
            case .needsReview(.lookupFailed(let why), _): return finish(.stopped(why))
            case .needsReview(.multiple, let matches):
                return offer(L("라이브러리에 같은 논문이 여러 개 있어요. 어느 것인지 골라 주세요:", "The library has this paper more than once. Pick which one:"), matches.map(Pick.item))
            case .needsReview(_, let matches) where !beside:
                return offer(L("라이브러리에 비슷한 항목이 있어요. 같은 논문이면 그 번호를, 다른 논문이면 마지막 번호를 골라 주세요:",
                               "The library has a similar item. Pick it if it is the same paper, or the last number if it is another one:"),
                             matches.map(Pick.item) + [.new(record)])
            case .needsReview: break
            }
        }
        let folderHint = { (id: String) in
            L("폴더에 넣으려면 mendeley_folder_add(folder: …, document_ids: [\"\(id)\"])를 쓰세요.", "To put it in a folder, use mendeley_folder_add(folder: …, document_ids: [\"\(id)\"]).")
        }
        if let existing {
            lines += [L("라이브러리 항목: ", "Library item: ") + existing.line, L("문서 id: ", "Document id: ") + existing.document]
            // In the library with no PDF: its free PDF is offered for that item alone (no record written).
            guard let into else { lines.append(L("쓸 것이 없어요. ", "Nothing to write. ") + folderHint(existing.document)); return finish(.stored) }
            let want: Expected, checked: Expected
            do {
                let files = try whole("/files", ["document_id": existing.document], accept: Self.fileType).filter { $0["document_id"] as? String == existing.document }
                if files.contains(where: Self.isPDF) {
                    lines.append(L("PDF: 이미 붙어 있어요. 쓸 것이 없어요. ", "PDF: attached already. Nothing to write. ") + folderHint(existing.document))
                    return finish(.stored)
                }
                checked = try expected(document: existing.document)
                want = record.map(Self.expected) ?? checked
                if let actualDOI = checked.doi, let wantedDOI = want.doi, actualDOI != wantedDOI {
                    return finish(.stopped(L("기존 항목의 DOI가 확인한 논문과 달라요. 대상 항목을 다시 확인해 주세요.",
                                             "The existing item's DOI differs from the checked paper. Check the destination again.")))
                }
            } catch { return finish(.stopped(Self.message(error))) }
            let found = freePDF(want, named, page: page, early: early, into: into)
            guard let pdf = found.pdf else {
                lines += [L("PDF: 무료 PDF 없음 — ", "PDF: no free PDF — ") + found.why, L("쓸 것이 없어요. ", "Nothing to write. ") + folderHint(existing.document), Self.byHand]
                return finish(.stored)
            }
            let profile: String
            do { profile = try profileID() } catch { return finish(.stopped(Self.message(error))) }
            lines += pdf.lines + [L("할 일: 기존 항목에 이 PDF 붙이기 (서지는 그대로, 폴더에 넣지 않음)", "Will do: attach this PDF to the existing item (its record unchanged, no folder)"),
                                  L("변경 전 → 변경 후", "Before → After"), L("• PDF 없음 → ", "• No PDF → ") + pdf.file.lastPathComponent + L(" 첨부", " attached")]
            var save = MendeleySave(file: pdf.file, sha1: pdf.sha1, profile: profile, target: .existing(existing.document))
            save.generation = plan.generation; save.reference = true; save.checkedDocument = checked
            plan.save = save; plan.file = pdf.file; plan.sha1 = pdf.sha1; onlyPDF = true
            return finish(.ready)
        }
        guard let record else { return type(L("어떤 논문인지 정해지지 않았어요.", "Which paper this is is not settled.")) }
        let profile: String
        do { profile = try profileID() } catch { return finish(.stopped(Self.message(error))) }
        let found: (pdf: Fetched?, why: String) = into.map { freePDF(Self.expected(record), named, page: page, early: early, into: $0) } ?? (nil, noPDF)

        let origin = record.origin == .crossref ? "Crossref" : record.origin == .catalog ? L("Mendeley 카탈로그", "the Mendeley catalog")
            : record.evidence.isEmpty ? L("직접 입력", "typed by you") : "arXiv"
        plan.sent = Self.sentLines(record)
        lines += plan.sent + [L("서지: ", "Record from: ") + origin + (record.evidence.isEmpty ? "" : " (" + record.evidence.joined(separator: ", ") + ")"),
                              L("라이브러리: 같은 DOI·arXiv·PMID나 같은 제목·첫 저자·연도의 항목 없음",
                                "Library: no item with the same DOI, arXiv id or PMID, or the same title, first author and year")]
        if beside { lines.append(L("비슷한 항목과 다른 논문이라고 골랐어요: 새 항목으로 등록해요.", "You picked it as another paper than the similar item: it is added as a new one.")) }
        var save = MendeleySave(file: found.pdf?.file, sha1: found.pdf?.sha1, profile: profile, target: .new(record))
        if let pdf = found.pdf {
            lines += pdf.lines + [L("할 일: 새 서지 항목 만들기 + 이 PDF 붙이기 (폴더에 넣지 않음)", "Will do: create a new library item and attach this PDF (no folder)"),
                                  L("변경 전 → 변경 후", "Before → After"), L("• 서지 항목 없음 → 새 서지 항목", "• No library item → new library item"),
                                  L("• PDF 없음 → ", "• No PDF → ") + pdf.file.lastPathComponent + L(" 첨부", " attached")]
            plan.file = pdf.file; plan.sha1 = pdf.sha1
        } else {
            lines += [L("PDF: 무료 PDF 없음 — ", "PDF: no free PDF — ") + found.why,
                      L("할 일: 새 서지 항목 만들기 (PDF 없음, 폴더에 넣지 않음)", "Will do: create a new library item (no PDF, no folder)"),
                      L("변경 전 → 변경 후", "Before → After"), L("• 서지 항목 없음 → 새 서지 항목", "• No library item → new library item")]
            if into != nil { lines.append(Self.byHand) }
        }
        save.generation = plan.generation; save.besideSimilar = beside; save.reference = true
        plan.save = save
        return finish(.ready)
    }

    static var byHand: String {
        L("PDF는 직접 받아서 채팅에 첨부해 주면 mendeley_pdf_check → mendeley_save_pdf로 이 항목에 붙일 수 있어요.",
          "Download the PDF yourself and attach it to the chat: mendeley_pdf_check → mendeley_save_pdf puts it on this item.")
    }

    // MARK: The free PDF (7/7)

    /// The paper a fetched PDF must be: its title and first author, its published DOI, its arXiv id and its preprints' DOIs.
    struct Expected: Equatable {
        var title: String, firstAuthor: String, doi: String?, arxiv: String?, preprints: Set<String>
        var year: Int? = nil, pmid: String? = nil
    }

    static func expected(_ record: MendeleyBib.Record) -> Expected {
        let doi = record.doi.flatMap(Self.doi)
        let prefix = "10.48550/arxiv."
        let preprints = Set(record.hasPreprint.compactMap(Self.doi))
        let related = preprints.filter { $0.hasPrefix(prefix) }
        let preprintDOI = doi.flatMap { $0.hasPrefix(prefix) ? $0 : nil } ?? (related.count == 1 ? related.first : nil)
        let arxiv = record.arxiv?.lowercased()
            ?? preprintDOI.map { String($0.dropFirst(prefix.count)) }
        return Expected(title: record.title, firstAuthor: record.authors.first.map { nameKey($0.last) } ?? "",
                        doi: doi.flatMap { $0.hasPrefix(prefix) ? nil : $0 }, arxiv: arxiv, preprints: preprints)
    }

    func referenceDocument(_ id: String) throws -> [String: Any] {
        guard Self.safeID(id), let document = try get("/documents/" + id, ["view": "client"], accept: Self.documentType).json else {
            throw MCPSession.Failure(message: "Mendeley sent no document.")
        }
        return document
    }

    func expected(document id: String) throws -> Expected { try Self.expected(referenceDocument(id)) }

    static func expected(_ document: [String: Any]) -> Expected {
        let ids = document["identifiers"] as? [String: Any] ?? [:]
        let first = (document["authors"] as? [[String: Any]])?.first.flatMap { $0["last_name"] as? String }.map(Self.nameKey) ?? ""
        let doi = (ids["doi"] as? String).flatMap(Self.doi)
        let prefix = "10.48550/arxiv."
        let arxiv = ((ids["arxiv"] as? String) ?? doi.flatMap { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil }).flatMap(PaperFetch.arxivID).map {
            $0.lowercased().replacingOccurrences(of: "v\\d+$", with: "", options: .regularExpression)
        }
        return Expected(title: document["title"] as? String ?? "", firstAuthor: first, doi: doi.flatMap { $0.hasPrefix(prefix) ? nil : $0 },
                        arxiv: arxiv, preprints: [], year: (document["year"] as? NSNumber)?.intValue,
                        pmid: (ids["pmid"] as? String).flatMap(Self.pmidKey))
    }

    // An earlier save or a live library match must still identify the approved paper before its file goes up.
    func matchesReference(_ record: MendeleyBib.Record, document id: String) throws -> Bool {
        let document = try referenceDocument(id)
        let doi = record.doi.flatMap(Self.doi) ?? record.arxiv.flatMap { Self.doi("10.48550/arxiv." + $0) }
        if let doi, let current = Self.documentDOI(document), doi != current { return false }
        let paper = MendeleyPDF.Paper(title: record.title, authors: record.authors.map { $0.last + ", " + $0.first }, year: record.year, doi: doi)
        return Self.relation(paper, document, pmid: record.pmid.flatMap(Self.pmidKey)) == .same
    }

    /// A fetched PDF kept for the save, and what the preview says of it.
    struct Fetched: Equatable {
        var file: URL, sha1: String, source: URL, size: Int, preprint: Bool
        var lines: [String] {
            let size = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
            return [L("PDF: ", "PDF: ") + source.absoluteString + " · " + size + " · SHA-1 " + String(sha1.prefix(12))]
                + (preprint ? [L("주의: 출판본이 아닌 preprint PDF예요. 서지는 출판본으로 등록하고 PDF는 preprint를 붙여요. 원하지 않으면 등록하지 마세요.",
                                 "Note: a preprint PDF, not the published version. The record is the published one and the PDF the preprint. Do not add it if that is not wanted.")] : [])
        }
    }

    /// Time for the free PDF (all addresses): the check answers within the bridge's limit.
    static var pdfTime: TimeInterval = 75

    /// Try the indexed addresses in order, returning the first PDF verified as this paper or its preprint.
    /// If none match, return the download and verification reasons.
    func freePDF(_ want: Expected, _ named: Named, page: LandingMeta?, early: (file: URL, sha1: String, source: URL)?, into folder: URL) -> (pdf: Fetched?, why: String) {
        let version = want.arxiv == named.arxiv ? named.arxivVersion : nil
        func judge(_ got: (file: URL, sha1: String, source: URL)) -> (pdf: Fetched?, why: String) {
            guard let data = try? Data(contentsOf: got.file), let pdf = Self.identify(data) else {
                return (nil, L("받은 파일을 PDF로 읽지 못했어요.", "The fetched file did not read as a PDF."))
            }
            guard pdf.sha1 == got.sha1 else {
                return (nil, L("받은 PDF가 확인 도중 바뀌었어요.", "The fetched PDF changed while it was being checked."))
            }
            if let version, PaperFetch.isArxiv(got.source), let stamp = pdf.arxivStampID,
               stamp != version, stamp != named.arxiv {
                return (nil, L("PDF에 인쇄된 arXiv 버전이 요청과 달라요.", "The arXiv version printed in the PDF differs from the requested one."))
            }
            switch Self.fit(pdf, want, from: got.source) {
            case .refused(let why):
                return (nil, L("받은 PDF(", "The fetched PDF (") + got.source.absoluteString + L(")는 쓰지 않아요: ", ") is not used: ") + why)
            case let fit: return (Fetched(file: got.file, sha1: got.sha1, source: got.source, size: data.count, preprint: fit == .preprint), "")
            }
        }
        var tried: [String] = []
        func verified(_ got: (file: URL, sha1: String, source: URL)) -> Fetched? {
            if let version, want.doi == nil || PaperFetch.isArxiv(got.source),
               !(PaperFetch.isArxiv(got.source) && PaperFetch.arxivID(got.source.path)?.lowercased() == version) {
                tried.append(L("요청한 arXiv 버전과 PDF 주소가 달라요.", "The PDF address does not match the requested arXiv version."))
                return nil
            }
            let outcome = judge(got)
            if outcome.pdf == nil { tried.append(outcome.why) }
            return outcome.pdf
        }
        if let early, let pdf = verified(early) { return (pdf, "") }
        let landing = named.link.flatMap(URL.init(string:)).flatMap { ["doi.org", "dx.doi.org", "www.doi.org"].contains($0.host?.lowercased() ?? "") ? nil : $0 }
        let list: [URL]
        if let version, want.doi == nil {
            list = [URL(string: "https://arxiv.org/pdf/" + version)].compactMap { $0 }
        } else {
            list = PaperFetch.candidates(doi: want.doi ?? want.arxiv.map { "10.48550/arxiv." + $0 }, arxiv: version ?? want.arxiv,
                                        pmcid: named.pmcid, landing: landing, page: page)
        }
        guard !list.isEmpty || !tried.isEmpty else {
            return (nil, L("무료로 받을 수 있는 PDF 주소를 찾지 못했어요 (arXiv·Europe PMC·Crossref·출판사 페이지·OpenAlex).",
                           "No free PDF address was found (arXiv, Europe PMC, Crossref, the publisher's page, OpenAlex)."))
        }
        let deadline = Date().addingTimeInterval(Self.pdfTime)
        for url in list where early == nil || (url != early?.source && url != page?.pdfURL) {
            guard Date() < deadline else { tried.append(L("나머지 주소는 시간이 다 돼서 시도하지 않았어요", "the other addresses were not tried, the time ran out")); break }
            switch PaperFetch.download(url, into: folder) {
            case .success(let got):
                if let pdf = verified(got) { return (pdf, "") }
            case .failure(let failure): tried.append((url.host ?? url.absoluteString) + ": " + Self.fetchReason(failure))
            }
        }
        return (nil, Self.unique(tried).prefix(6).joined(separator: "; "))
    }

    enum Fit: Equatable { case same, preprint, refused(String) }

    /// Whether a fetched PDF is the paper: the DOI the file settles on (its metadata or a labelled one on the first page, as the
    /// PDF check reads it) is the paper's, or its arXiv or preprint DOI; with none, the first page's title and first author.
    /// Another DOI, another title, a scan or an author the page does not show is refused: no guess goes onto the item.
    /// Which version it is comes after: a file from arXiv for a published paper is its preprint, whatever DOI it prints.
    static func fit(_ pdf: MendeleyPDF, _ want: Expected, from source: URL) -> Fit {
        let fromArxiv = PaperFetch.isArxiv(source)
        let published = want.doi.map { !$0.hasPrefix("10.48550/arxiv.") } ?? false
        let version: Fit = fromArxiv && published ? .preprint : .same
        let preprintDOI = want.arxiv.flatMap { doi("10.48550/arxiv." + $0) }
        let title = titleKey(want.title)
        let titled = !title.isEmpty && pdf.paper.title.map(titleKey) == title
        let author = pdf.paper.authors.first.map(lastName) ?? ""
        let byline: Bool? = author.isEmpty || want.firstAuthor.isEmpty ? nil : author == want.firstAuthor
        if pdf.scanned { return .refused(L("첫 쪽에 글자가 거의 없어서(스캔) 같은 논문인지 확인하지 못했어요.", "its first page has almost no text (a scan), so it could not be checked.")) }
        if let ours = pdf.paper.doi {
            if ours == want.doi || (want.doi == nil && ours == preprintDOI) { return version }
            if ours == preprintDOI || want.preprints.contains(ours) { return .preprint }
            // arXiv's stamp with no arXiv id known for the paper: only with the same title and the same first author, read.
            if ours.hasPrefix("10.48550/arxiv."), published, preprintDOI == nil, titled, byline == true { return .preprint }
            return .refused(L("PDF의 DOI(\(ours))가 이 논문과 달라요.", "its DOI (\(ours)) is not this paper's."))
        }
        // Some arXiv copies print both their own stamp and the DOI of the published paper.
        if published, let publication = want.doi, let stamp = pdf.arxivStampDOI, Set(pdf.doiChoices) == [publication, stamp] {
            let sourceID = fromArxiv ? PaperFetch.arxivID(source.path) : nil
            let matchesSource = sourceID.flatMap { doi("10.48550/arxiv." + $0) } == stamp
            let linked = stamp == preprintDOI || want.preprints.contains(stamp)
            let matchesCitation = preprintDOI == nil && titled && byline == true && pdf.titleChoices.isEmpty
            if linked && (!fromArxiv || matchesSource) { return .preprint }
            if matchesSource && matchesCitation { return .preprint }
        }
        guard pdf.doiChoices.isEmpty, pdf.titleChoices.isEmpty else {
            return .refused(L("PDF의 DOI나 제목을 하나로 확정하지 못했어요.", "The PDF's DOI or title could not be settled."))
        }
        guard titled else {
            return .refused(pdf.paper.title.map { L("제목이 달라요: ", "another title: ") + $0 } ?? L("DOI도 제목도 읽지 못했어요.", "neither a DOI nor a title could be read."))
        }
        guard byline == true else { return .refused(L("제목은 맞지만 첫 저자를 확인하지 못했어요.", "the title fits, but the first author could not be confirmed.")) }
        return version
    }

    static func fetchReason(_ failure: FetchFailure) -> String {
        switch failure {
        case .blockedByPublisher: return L("출판사가 막았어요 (403·429·봇 확인·로그인)", "the publisher refused (403, 429, a bot check or a login)")
        case .httpStatus(let status): return "HTTP \(status)"
        case .notPDF: return L("PDF가 아닌 페이지가 왔어요", "a page came instead of a PDF")
        case .notHTTPS: return L("https 주소가 아니에요", "not an https address")
        case .blockedAddress: return L("내부망 주소라 막았어요", "a private network address, refused")
        case .tooLarge: return L("100 MB가 넘어요", "over 100 MB")
        case .timeout: return L("시간 초과", "timed out")
        case .tooManyRedirects: return L("리디렉션이 너무 많아요", "too many redirects")
        case .network(let why): return L("연결 실패: ", "connection failed: ") + why
        case .saveFailed(let why): return L("채팅 폴더에 저장하지 못했어요: ", "could not keep it in the chat folder: ") + why
        }
    }

    /// nil while the plan still holds: Mendeley and adding records on, the same login. Else why to check again.
    public func current(_ plan: MendeleyReferencePlan) -> String? {
        guard Self.isOn(), Self.saves(Self.referenceAddTool) else { return L("Mendeley 서지 등록이 꺼졌어요.", "Adding records to Mendeley was switched off.") }
        guard active, loginGeneration == plan.generation else { return Self.switched }
        if let file = plan.file {
            guard Self.saves(Self.saveTool) else { return L("Mendeley PDF 저장이 차단됐어요.", "Saving PDFs to Mendeley was blocked.") }
            // The fetched file is read again: other bytes under that name (the AI may write in the chat folder) are not the PDF checked.
            guard (try? FileManager.default.attributesOfItem(atPath: file.path))?[.type] as? FileAttributeType == .typeRegular,
                  let data = try? Data(contentsOf: file), Self.sha1(data) == plan.sha1 else {
                return L("확인한 뒤 받은 PDF 파일이 바뀌었거나 없어졌어요.", "The fetched PDF changed or is gone since it was checked.")
            }
        }
        return nil
    }

    // The record for what the text names: an identifier's own record, the user's title, a PubMed id through Europe PMC,
    // a reference line through Crossref. `pmid` gets the PubMed id Europe PMC gives for a PMC id, `doi` the DOI it lists.
    private func resolve(_ named: Named, _ typed: MendeleyPDF.Paper?, page: LandingMeta?, pageWhy: String?, pdfPaper: MendeleyPDF.Paper?,
                         pmid: inout String?, doi pmidDOI: inout String?) -> MendeleyBib.Outcome {
        if let id = named.arxiv {
            let versionRecord = named.arxivVersion.flatMap { Self.arxivRecord(id, version: $0) }
            if let versionRecord { return .found(versionRecord) }
            let outcome = lookup(MendeleyPDF.Paper(title: typed?.title, authors: typed?.authors ?? [], year: typed?.year, doi: "10.48550/arxiv." + id))
            switch outcome {
            case .manual, .failed:
                if named.arxivVersion == nil, let record = Self.arxivRecord(id, version: id) { return .found(record) }
            case .found, .choose: break
            }
            return outcome
        }
        if let doi = named.doi ?? typed?.doi.flatMap(Self.doi) {
            return lookup(MendeleyPDF.Paper(title: typed?.title ?? pdfPaper?.title, authors: typed?.authors ?? pdfPaper?.authors ?? [],
                                            year: typed?.year ?? pdfPaper?.year, doi: doi))
        }
        if let typed, typed.title != nil { return lookup(typed) }
        if let pdfPaper { return lookup(pdfPaper) }
        if let id = named.pmid ?? named.pmcid {
            let found: EuropePMC?
            do { found = try europePMC(id) } catch { return .failed(L("Europe PMC 조회에 실패했어요: ", "The Europe PMC lookup failed: ") + Self.message(error)) }
            guard let found else {
                return .manual(L("Europe PMC에 그 번호(\(id))가 없어요. DOI나 제목·저자·연도를 알려 주세요.", "Europe PMC does not know \(id). Give the DOI, or the title, authors and year."))
            }
            if pmid == nil { pmid = found.pmid }
            pmidDOI = found.doi
            let outcome = lookup(found.paper)
            if case .manual = outcome {
                return .manual(L("Europe PMC에만 있어요: ", "Only Europe PMC has it: ") + found.line
                               + L(". 맞으면 이 제목·저자·연도로 다시 불러 주세요(사용자가 확인한 값만).", ". If it is right, call again with this title, authors and year (as the user confirms them)."))
            }
            return outcome
        }
        if named.link != nil {
            let ask = L(" 논문의 DOI나 제목·저자·연도를 알려 주세요.", " Give the paper's DOI, or its title, authors and year.")
            // The page's own title and authors (no DOI in its tags) are searched like a typed title, never taken as the user's.
            if let page, let title = page.title, !page.authors.isEmpty {
                let outcome = lookup(MendeleyPDF.Paper(title: title, authors: page.authors, year: page.year))
                guard case .manual = outcome else { return outcome }
                return .manual(L("링크에서 DOI를 못 찾았고, 페이지의 제목(", "Found no DOI in the link, and the page's title (") + title + L(")으로도 찾지 못했어요.", ") found nothing either.") + ask)
            }
            return .manual(L("링크에서 DOI를 못 찾았어요", "Found no DOI in the link") + (pageWhy.map { L(" (페이지: ", " (the page: ") + $0 + ")" } ?? "") + "." + ask)
        }
        return citation(named.line ?? "")
    }

    // The arXiv abstract page carries the citation of that identifier, including for an explicit version.
    private static func arxivRecord(_ id: String, version: String) -> MendeleyBib.Record? {
        guard let url = URL(string: "https://arxiv.org/abs/" + version),
              case .success(let page) = PaperFetch.meta(url, accepting: {
                  PaperFetch.isArxiv($0) && $0.path.lowercased() == "/abs/" + version
              }),
              let title = page.title.map(plainTitle), !title.isEmpty, !page.authors.isEmpty, let year = page.year else { return nil }
        var record = MendeleyBib.Record.typed(title: title, authors: page.authors.map(Self.author), year: year, doi: "10.48550/arxiv." + id)
        record.type = "working_paper"; record.arxiv = id; record.evidence = [url.absoluteString]
        return record
    }

    /// A reference line: Crossref's bibliographic search, taken alone only when one hit's title, first author and year are
    /// all in the line and no other hit's title is; else the hits are offered.
    func citation(_ line: String) -> MendeleyBib.Outcome {
        let hits: [MendeleyBib.Record]
        do { hits = try crossrefSearch(bibliographic: line) } catch { return .failed(L("서지 조회에 실패했어요: ", "The bibliographic lookup failed: ") + Self.message(error)) }
        guard !hits.isEmpty else {
            return .manual(L("Crossref에서 그 인용문의 논문을 찾지 못했어요. DOI나 제목·저자·연도를 알려 주세요.", "Crossref found no paper for that reference. Give the DOI, or the title, authors and year."))
        }
        let key = Self.titleKey(line), words = Set(key.split(separator: " ").map(String.init))
        func titled(_ record: MendeleyBib.Record) -> Bool {
            let title = Self.titleKey(record.title)
            return title.split(separator: " ").count >= 2 && (" " + key + " ").contains(" " + title + " ")
        }
        func sure(_ record: MendeleyBib.Record) -> Bool {
            let last = record.authors.first.map { Self.titleKey($0.last).split(separator: " ").map(String.init) } ?? []
            return titled(record) && !last.isEmpty && last.allSatisfy(words.contains) && record.year.map { words.contains(String($0)) } == true
        }
        let named = hits.filter(titled), certain = hits.filter(sure)
        if certain.count == 1, named.count == 1, let hit = certain.first {
            // Its DOI's own record, as for a typed DOI (a preprint's published versions are offered there).
            let author = hit.authors.first.map { Self.squeeze($0.last + ", " + $0.first) }
            return lookup(MendeleyPDF.Paper(title: hit.title, authors: [author].compactMap { $0 }, year: hit.year, doi: hit.doi))
        }
        return .choose(.similar, named + hits.filter { !titled($0) })
    }

    /// The record as it is sent: the PubMed id, the arXiv id when it is the arXiv paper, and the websites (the user's link,
    /// unless it is a doi.org address, and the DOI's address).
    static func dressed(_ record: MendeleyBib.Record, _ named: Named, pmid: String?) -> MendeleyBib.Record {
        var record = record
        if record.pmid == nil { record.pmid = pmid }
        if record.arxiv == nil, let arxiv = named.arxiv, record.doi == nil || record.doi == "10.48550/arxiv." + arxiv { record.arxiv = arxiv }
        let link = named.link.flatMap { $0.lowercased().contains("doi.org/") ? nil : $0 }
        let address = (record.doi ?? record.arxiv.map { "10.48550/arxiv." + $0 }).map { "https://doi.org/" + $0 }
        record.websites = unique([link, address].compactMap { $0 })
        return record
    }

    static func sentLines(_ record: MendeleyBib.Record) -> [String] {
        let people = record.authors.map { $0.first.isEmpty ? $0.last : "\($0.last), \($0.first)" }
        var lines = [L("제목: ", "Title: ") + record.title,
                     L("저자: ", "Authors: ") + (people.isEmpty ? "-" : people.prefix(12).joined(separator: "; ") + (people.count > 12 ? " et al." : ""))
                     + (record.year.map { " (\($0))" } ?? ""),
                     L("유형: ", "Type: ") + record.type]
        let place = [record.source, record.volume.map { L("권 ", "vol. ") + $0 }, record.issue.map { L("호 ", "no. ") + $0 }, record.pages.map { "pp. " + $0 }]
            .compactMap { $0 }
        if !place.isEmpty { lines.append(L("출처: ", "Source: ") + place.joined(separator: ", ")) }
        let ids = [record.doi.map { "DOI " + $0 }, record.arxiv.map { "arXiv " + $0 }, record.pmid.map { "PMID " + $0 }].compactMap { $0 }
        lines.append(L("식별자: ", "Identifiers: ") + (ids.isEmpty ? L("없음", "none") : ids.joined(separator: ", ")))
        if !record.websites.isEmpty { lines.append(L("웹사이트: ", "Websites: ") + record.websites.joined(separator: ", ")) }
        return lines
    }

    static func referenceReason(_ why: MendeleyBib.Reason) -> String {
        switch why {
        case .wrongDOI: return L("그 DOI의 기록이 입력과 맞지 않거나 어디에도 없어요. 맞는 논문을 골라 주세요:", "That DOI's record does not fit the input, or no index knows it. Pick the right paper:")
        case .similar: return L("비슷한 논문이 여러 개예요. 맞는 것을 골라 주세요:", "Several similar papers fit. Pick the right one:")
        case .unverified: return L("검색 결과가 하나지만 DOI·연도로 확인하지 못했어요. 맞으면 골라 주세요:", "One search hit, but no DOI or year confirms it. Pick it if it is right:")
        case .versions: return L("프리프린트와 출판본이 있어요. 어느 쪽을 등록할지 골라 주세요:", "There is a preprint and a published version. Pick which one to add:")
        }
    }

    // MARK: Europe PMC (no login; only the PubMed or PMC id in the address)

    static let europePMCSearch = URL(string: "https://www.ebi.ac.uk/europepmc/webservices/rest/search")!

    struct EuropePMC {
        var pmid: String?, doi: String?, title: String?
        var authors: [String]
        var year: Int?, source: String?
        var paper: MendeleyPDF.Paper { .init(title: title, authors: authors, year: year, doi: doi) }
        var line: String {
            [authors.prefix(3).joined(separator: "; "), year.map { "(\($0))" }, title, source].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        }
    }

    /// The paper Europe PMC lists under a PMID or PMC id; nil when it lists none.
    func europePMC(_ id: String) throws -> EuropePMC? {
        let pmc = id.hasPrefix("PMC")
        var address = URLComponents(url: Self.europePMCSearch, resolvingAgainstBaseURL: false)!
        address.queryItems = [("format", "json"), ("pageSize", "3"), ("query", pmc ? "PMCID:" + id : "EXT_ID:" + id + " AND SRC:MED"), ("resultType", "lite")]
            .map { URLQueryItem(name: $0.0, value: $0.1) }
        func once() throws -> MCPHTTP.Reply {
            let reply = try MCPHTTP.send(address.url!, method: "GET", headers: ["Accept": "application/json", "User-Agent": "AI-Illuminati/1 (Mendeley register)"], timeout: 20)
            guard (200...299).contains(reply.status) else { throw MCPSession.Failure(message: "Europe PMC answered HTTP \(reply.status).") }
            return reply
        }
        let reply: MCPHTTP.Reply
        do { reply = try once() } catch { reply = try once() }
        guard let list = (reply.json?["resultList"] as? [String: Any])?["result"] as? [[String: Any]] else {
            throw MCPSession.Failure(message: "Europe PMC sent no list.")
        }
        // Only the record for this very id: a search may answer with others.
        guard let hit = list.first(where: { pmc ? ($0["pmcid"] as? String)?.uppercased() == id : ($0["pmid"] as? String).flatMap(Self.pmidKey) == id }) else { return nil }
        func text(_ key: String) -> String? { (hit[key] as? String).map(Self.plainTitle).flatMap { $0.isEmpty ? nil : $0 } }
        // "Kim Y, Prieto M." → "Kim, Y", "Prieto, M": the family name first, as lastName reads it.
        let authors = (text("authorString") ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ".")).components(separatedBy: ", ").compactMap { name -> String? in
            let words = Self.squeeze(name).split(separator: " ")
            guard let initials = words.last else { return nil }
            return words.count > 1 ? words.dropLast().joined(separator: " ") + ", " + initials : String(initials)
        }
        let title = text("title").map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
        return EuropePMC(pmid: text("pmid").flatMap(Self.pmidKey), doi: text("doi").flatMap(Self.doi), title: title, authors: authors,
                         year: text("pubYear").flatMap { Int($0) }, source: text("journalTitle"))
    }
}
