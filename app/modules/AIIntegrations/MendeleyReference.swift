import Foundation
import AILocalization

// Adding a paper from a DOI, a link or a reference line, with no PDF (tools 5/7). The text is read for a DOI, an arXiv id,
// a PubMed or PMC id; a publisher's page only by the DOI in its address (the page reader of 6/7, citation_doi and the like,
// is joined in 7/7); a reference line goes to Crossref's bibliographic search. The record comes from step 2's lookup and the
// library is compared without the file list (identifiers first, then title, first author and year). Reads only: after the
// user's card `register` sends the one POST /documents (MendeleyTools). What leaves the Mac: the identifier, a reference
// line for the search, titles and names, as in step 2.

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
    let generation: Int
}

extension Mendeley {
    public static let referenceCheckTool = "mendeley_reference_check", referenceAddTool = "mendeley_reference_add"

    /// What the user's text names before any lookup.
    struct Named: Equatable {
        var doi: String?, arxiv: String?, pmid: String?, pmcid: String?, link: String?, line: String?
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
        // arXiv: its address, "arXiv:" and the id, its DataCite DOI, or a bare id, new or old style (the version dropped).
        let arxiv = "([a-z][a-z.-]*/\\d{7}|\\d{4}\\.\\d{4,5})"
        named.arxiv = first("arxiv\\.org/(?:abs|pdf|html)/" + arxiv) ?? first("\\barxiv\\s*:\\s*" + arxiv) ?? first("10\\.48550/arxiv\\." + arxiv)
            ?? first("^(\\d{4}\\.\\d{4,5}|[a-z][a-z.-]*/\\d{7})(?:v\\d+)?$")
        if named.arxiv == nil, var found = doi(text) {
            // A publisher's address goes on after the DOI with the page's view ("/full", "/abstract", "/pdf").
            // A DOI resolver's path is the DOI itself, kept whole.
            if let link = named.link, URL(string: link)?.host.map({ !["doi.org", "dx.doi.org", "www.doi.org"].contains($0.lowercased()) }) == true {
                while let tail = found.range(of: "/(full|abstract|pdf|epdf|epub|pdfdirect|html|meta|metrics|figures|references|citedby|suppl|summary|fulltext|info)$",
                                             options: .regularExpression) { found.removeSubrange(tail) }
            }
            named.doi = found
        }
        named.pmid = (first("pubmed\\.ncbi\\.nlm\\.nih\\.gov/(\\d{1,9})") ?? first("\\bpmid\\s*:?\\s*(\\d{1,9})\\b") ?? first("^(\\d{1,9})$")).flatMap(pmidKey)
        named.pmcid = first("\\b(pmc\\d{4,9})\\b").map { $0.uppercased() }
        if named.doi == nil, named.arxiv == nil, named.pmid == nil, named.pmcid == nil, named.link == nil { named.line = text }
        return named
    }

    /// One paper's progress key for a record saved with no PDF (MendeleySave.key): DOI, arXiv id, PMID, else title and year.
    static func referenceKey(_ record: MendeleyBib.Record) -> String {
        if let doi = record.doi.flatMap(doi) { return "doi:" + doi }
        if let arxiv = record.arxiv?.lowercased(), !arxiv.isEmpty { return "arxiv:" + arxiv }
        if let pmid = record.pmid.flatMap(pmidKey) { return "pmid:" + pmid }
        return "title:" + titleKey(record.title) + "|" + (record.year.map(String.init) ?? "")
    }

    enum Pick: Equatable { case record(MendeleyBib.Record), item(MendeleyPDF.Match), new(MendeleyBib.Record) }
    private static let pickLock = NSLock()
    private static var picks: [String: [Pick]] = [:]   // by scope, login and the named paper: the list shown there

    /// The plan for the user's text; `ask` carries a number from the last list, or the title, authors and year the user
    /// confirmed. Never on the main thread.
    public func referencePlan(_ input: String, _ ask: MendeleyAsk = MendeleyAsk()) -> MendeleyReferencePlan {
        let named = Self.named(input)
        var plan = MendeleyReferencePlan(input: input, generation: loginGeneration)
        var lines: [String] = []
        func finish(_ stage: MendeleyPlan.Stage, _ more: [String] = []) -> MendeleyReferencePlan {
            plan.stage = stage
            let result: String
            switch stage {
            case .stored: result = L("있음", "in the library")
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
        guard !named.isEmpty || typed?.title != nil || typed?.doi != nil else {
            return finish(.type, [L("DOI·링크·PMID나 참고문헌 한 줄을 넣어 주세요.", "Give a DOI, a link, a PMID or one reference line.")])
        }
        let pickKey = "\(ask.scope)|\(plan.generation)|\(plan.key)"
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
            switch resolve(named, typed, pmid: &pmid, doi: &pmidDOI) {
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
        if let existing {
            lines += [L("라이브러리 항목: ", "Library item: ") + existing.line, L("문서 id: ", "Document id: ") + existing.document,
                      L("쓸 것이 없어요. 폴더에 넣으려면 mendeley_folder_add(folder: …, document_ids: [\"\(existing.document)\"])를 쓰세요.",
                        "Nothing to write. To put it in a folder, use mendeley_folder_add(folder: …, document_ids: [\"\(existing.document)\"]).")]
            return finish(.stored)
        }
        guard let record else { return type(L("어떤 논문인지 정해지지 않았어요.", "Which paper this is is not settled.")) }
        let profile: String
        do { profile = try profileID() } catch { return finish(.stopped(Self.message(error))) }

        let origin = record.origin == .crossref ? "Crossref" : record.origin == .catalog ? L("Mendeley 카탈로그", "the Mendeley catalog") : L("직접 입력", "typed by you")
        plan.sent = Self.sentLines(record)
        lines += plan.sent + [L("서지: ", "Record from: ") + origin + (record.evidence.isEmpty ? "" : " (" + record.evidence.joined(separator: ", ") + ")"),
                              L("라이브러리: 같은 DOI·arXiv·PMID나 같은 제목·첫 저자·연도의 항목 없음",
                                "Library: no item with the same DOI, arXiv id or PMID, or the same title, first author and year")]
        if beside { lines.append(L("비슷한 항목과 다른 논문이라고 골랐어요: 새 항목으로 등록해요.", "You picked it as another paper than the similar item: it is added as a new one.")) }
        lines += [L("할 일: 새 서지 항목 만들기 (PDF 없음, 폴더에 넣지 않음)", "Will do: create a new library item (no PDF, no folder)"),
                  L("변경 전 → 변경 후", "Before → After"), L("• 서지 항목 없음 → 새 서지 항목", "• No library item → new library item")]
        var save = MendeleySave(file: nil, sha1: nil, profile: profile, target: .new(record))
        save.generation = plan.generation; save.besideSimilar = beside
        plan.save = save
        return finish(.ready)
    }

    /// nil while the plan still holds: Mendeley and adding records on, the same login. Else why to check again.
    public func current(_ plan: MendeleyReferencePlan) -> String? {
        guard Self.isOn(), Self.saves(Self.referenceAddTool) else { return L("Mendeley 서지 등록이 꺼졌어요.", "Adding records to Mendeley was switched off.") }
        guard active, loginGeneration == plan.generation else { return Self.switched }
        return nil
    }

    // The record for what the text names: an identifier's own record, the user's title, a PubMed id through Europe PMC,
    // a reference line through Crossref. `pmid` gets the PubMed id Europe PMC gives for a PMC id, `doi` the DOI it lists.
    private func resolve(_ named: Named, _ typed: MendeleyPDF.Paper?, pmid: inout String?, doi pmidDOI: inout String?) -> MendeleyBib.Outcome {
        if let doi = named.doi ?? named.arxiv.map({ "10.48550/arxiv." + $0 }) ?? typed?.doi.flatMap(Self.doi) {
            return lookup(MendeleyPDF.Paper(title: typed?.title, authors: typed?.authors ?? [], year: typed?.year, doi: doi))
        }
        if let typed, typed.title != nil { return lookup(typed) }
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
            return .manual(L("링크에서 DOI를 못 찾았어요. 논문의 DOI나 제목·저자·연도를 알려 주세요.", "Found no DOI in the link. Give the paper's DOI, or its title, authors and year."))
        }
        return citation(named.line ?? "")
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
