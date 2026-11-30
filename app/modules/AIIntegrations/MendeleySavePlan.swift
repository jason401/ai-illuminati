import Foundation
import AIAccounts
import AILocalization

// Putting a chat's PDF into Mendeley, step 4 of 4: steps 1–3 joined into what the user sees before the one confirmation.
// The file is checked (step 1), a new paper's record looked up (step 2), and the plan says what Allow would write
// (step 3's `MendeleySave`): the item, whether it already has another PDF, the folder, each action. A file already in the
// library is only shown; several fits are offered to pick, an unknown paper is typed by the user. Reads only, like
// steps 1 and 2; the app shows the card and runs `register` (MendeleyTools.swift). Saving asks for approval by default.

/// What one Allow would write for a picked PDF, or why there is nothing to allow yet.
public struct MendeleyPlan: Equatable {
    public enum Stage: Equatable {
        case stored            // these very bytes are in the library already: shown, nothing to write
        case choose            // several records or library items fit: the user picks one by its number
        case type              // the file does not say which paper it is, or no index has it: the user types it
        case ready             // `save` is what Allow writes
        case stopped(String)   // cannot go on now (not a PDF, signed out, a lookup failed, no such folder)
    }
    public let file: URL
    public internal(set) var sha1 = ""
    public internal(set) var stage: Stage = .stopped("")
    public internal(set) var save: MendeleySave?
    public internal(set) var preview = ""   // the lines the chat and the card show
    let generation: Int                      // the login it was checked in
}

/// What the user picked or typed after a first check: a number from the offered list, the paper's record when the file
/// did not settle it, an existing personal folder (its name or id). `scope` is who was shown the list (the app: chat and
/// AI), so a number only ever means a list that chat saw.
public struct MendeleyAsk: Equatable {
    public var choice: Int?, paper: MendeleyPDF.Paper?, source: String?, folder: String?, scope: String
    public init(choice: Int? = nil, paper: MendeleyPDF.Paper? = nil, source: String? = nil, folder: String? = nil, scope: String = "") {
        self.choice = choice; self.paper = paper; self.source = source; self.folder = folder; self.scope = scope
    }
}

extension Mendeley {
    /// Saving a checked attachment is available while both PDF tools are unblocked.
    public static func savesPDFs() -> Bool { definition(saveTool)?.unblocked == true }

    enum Offer: Equatable { case record(MendeleyBib.Record), item(MendeleyPDF.Match) }
    private static let offerLock = NSLock()
    private static var offered: [String: [Offer]] = [:]   // by scope, login and the file's SHA-1: the list shown there, so a number means what they saw

    /// The plan for `file` with what the user said so far. Never on the main thread.
    public func plan(_ file: URL, _ ask: MendeleyAsk = MendeleyAsk()) -> MendeleyPlan {
        var plan = MendeleyPlan(file: file, generation: loginGeneration)
        var lines = [L("파일: ", "File: ") + file.lastPathComponent]
        func finish(_ stage: MendeleyPlan.Stage, _ more: [String] = []) -> MendeleyPlan {
            plan.stage = stage
            if case .stopped(let why) = stage { lines.append(why) }
            plan.preview = (lines + more).joined(separator: "\n")
            return plan
        }
        guard Self.isOn() else { return finish(.stopped(L("Mendeley가 꺼져 있어요.", "Mendeley is switched off."))) }
        guard active else { return finish(.stopped(L("Mendeley에 로그인되어 있지 않아요.", "Not signed in to Mendeley."))) }
        let typed = ask.paper.flatMap { $0 == MendeleyPDF.Paper() ? nil : $0 }
        let (found, first) = checkPDF(at: file, as: typed)
        guard let pdf = found else { return finish(.stopped(L("PDF가 아니에요.", "Not a PDF."))) }
        plan.sha1 = pdf.sha1
        lines[0] += " · SHA-1 " + String(pdf.sha1.prefix(12))
        let offerKey = "\(ask.scope)|\(plan.generation)|\(pdf.sha1)"
        func offer(_ why: String, _ list: [Offer], also: [String] = []) -> MendeleyPlan {
            Self.offerLock.locked {
                if Self.offered.count > 200 { Self.offered = [:] }
                Self.offered[offerKey] = list
            }
            var more = [why]
            for (n, item) in list.enumerated() {
                switch item {
                case .record(let record): more.append("\(n + 1). " + L("새 항목: ", "New item: ") + Self.recordLine(record))
                case .item(let match): more.append("\(n + 1). " + L("기존 항목: ", "Existing item: ") + match.line)
                }
            }
            return finish(.choose, more + also)
        }
        func type(_ why: String) -> MendeleyPlan {
            var more = [why]
            if !pdf.titleChoices.isEmpty { more.append(L("파일에 보이는 제목: ", "Titles in the file: ") + pdf.titleChoices.joined(separator: " / ")) }
            if !pdf.doiChoices.isEmpty { more.append(L("파일에 보이는 DOI: ", "DOIs in the file: ") + pdf.doiChoices.joined(separator: ", ")) }
            more.append(L("제목·저자·연도(있으면 DOI·출처)를 확인해서 알려 주세요.", "Please check and give the title, authors and year (and DOI and source if known)."))
            return finish(.type, more)
        }

        // A number picks from the list this chat was shown last for this file; without one (or a stale one) the file is checked
        // as it is. These bytes found in the library now win over any pick.
        var picked = ask.choice.flatMap { n in Self.offerLock.locked { Self.offered[offerKey] }.flatMap { n >= 1 && n <= $0.count ? $0[n - 1] : nil } }
        if case .sameAttachment = first { picked = nil }
        var check = first, record: MendeleyBib.Record?
        switch picked {
        case .item(let match)?: check = .existingWithoutPDF(match)   // whether it has a PDF is read below
        case .record(let chosen)?: record = chosen; check = recheck(pdf, with: chosen)
        case nil:
            guard case .newCandidate = check else { break }
            switch lookup(pdf.paper) {
            case .found(let looked): record = looked; check = recheck(pdf, with: looked)
            case .choose(let why, let list): return offer(Self.reason(why), list.map(Offer.record))
            case .failed(let why): return finish(.stopped(why))
            case .manual(let why):
                guard let paper = typed, let title = paper.title, !Self.squeeze(title).isEmpty, !paper.authors.isEmpty else { return type(why) }
                let own = MendeleyBib.Record.typed(title: title, authors: paper.authors.map(Self.author), year: paper.year, source: ask.source, doi: paper.doi)
                record = own; check = recheck(pdf, with: own)
            }
        }

        var target: MendeleySave.Target, other = false, item: MendeleyPDF.Match?
        switch check {
        case .notPDF: return finish(.stopped(L("PDF가 아니에요.", "Not a PDF.")))
        case .sameAttachment(let match):
            lines += [L("이미 저장돼 있어요: ", "Already saved: ") + match.line,
                      L("이 PDF(같은 내용)가 이 항목에 붙어 있어요. 쓸 것이 없어요.", "This PDF (the same bytes) is attached to that item. Nothing to write.")]
            return finish(.stored)
        case .existingWithoutPDF(let match): target = .existing(match.document); item = match
        case .existingWithOtherPDF(let match): target = .existing(match.document); item = match; other = true
        case .newCandidate:
            guard let record else { return type(L("어떤 논문인지 정해지지 않았어요.", "Which paper this is is not settled.")) }
            target = .new(record)
        case .needsReview(.lookupFailed(let why), _): return finish(.stopped(why))
        case .needsReview(.identify, let matches):
            if !matches.isEmpty {
                return offer(Self.review(.identify), matches.map(Offer.item),
                             also: [L("목록에 없으면 제목·저자·연도를 알려 주세요.", "If it is none of them, give the title, authors and year.")])
            }
            return type(Self.review(.identify))
        case .needsReview(let why, let matches): return offer(Self.review(why), matches.map(Offer.item))
        }

        // An existing item: the library's own title, authors and DOI, and whether a PDF is on it now.
        var fields = (title: pdf.paper.title ?? "", authors: pdf.paper.authors.joined(separator: "; "), year: pdf.paper.year, doi: pdf.paper.doi)
        if case .new(let record) = target {
            fields = (record.title, record.authors.map { $0.first.isEmpty ? $0.last : "\($0.last), \($0.first)" }.joined(separator: "; "), record.year,
                     record.doi ?? record.arxiv.map { "arXiv:" + $0 })
        }
        if case .existing(let id) = target {
            do {
                if let document = try get("/documents/" + id, ["view": "client"], accept: Self.documentType).json {
                    fields = (document["title"] as? String ?? fields.title, Self.authors(document, most: 6), (document["year"] as? NSNumber)?.intValue ?? fields.year,
                             (document["identifiers"] as? [String: Any])?["doi"] as? String ?? fields.doi)
                }
                other = try whole("/files", ["document_id": id], accept: Self.fileType).contains { $0["document_id"] as? String == id && Self.isPDF($0) }
            } catch { return finish(.stopped(Self.message(error))) }
        }

        // The folder: one of the user's own (no group), by id or name; none is ever made.
        var folder: (id: String, name: String, containsTarget: Bool)?
        if let wanted = ask.folder.map(Self.squeeze), !wanted.isEmpty {
            let own: [[String: Any]]
            do { own = try whole("/folders", ["limit": "500"], accept: Self.folderType).filter { ($0["group_id"] as? String ?? "").isEmpty } }
            catch { return finish(.stopped(Self.message(error))) }
            let fits = own.filter { $0["id"] as? String == wanted }.isEmpty
                ? own.filter { ($0["name"] as? String).map { $0.compare(wanted, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame } == true }
                : own.filter { $0["id"] as? String == wanted }
            guard fits.count == 1, let id = fits[0]["id"] as? String, Self.safeID(id) else {
                let names = own.compactMap { folder in (folder["name"] as? String).map { "\($0) (\(folder["id"] as? String ?? "?"))" } }
                return finish(.stopped((fits.isEmpty ? L("내 폴더 중에 '\(wanted)'가 없어요. 폴더는 새로 만들지 않아요.", "None of your folders is '\(wanted)'; no folder is made.")
                                                     : L("'\(wanted)' 폴더가 여러 개예요. id로 골라 주세요.", "Several folders are named '\(wanted)'; pick one by id."))
                                       + "\n" + L("내 폴더: ", "Your folders: ") + (names.isEmpty ? "-" : names.joined(separator: ", "))))
            }
            var containsTarget = false
            if case .existing(let document) = target {
                do {
                    containsTarget = try whole("/folders/\(id)/documents", ["limit": "500"], accept: Self.documentType)
                        .contains { $0["id"] as? String == document }
                } catch { return finish(.stopped(Self.message(error))) }
            }
            folder = (id, fits[0]["name"] as? String ?? id, containsTarget)
        }
        let profile: String
        do { profile = try profileID() } catch { return finish(.stopped(Self.message(error))) }

        lines += [L("제목: ", "Title: ") + (fields.title.isEmpty ? "-" : fields.title),
                  L("저자: ", "Authors: ") + (fields.authors.isEmpty ? "-" : fields.authors) + (fields.year.map { " (\($0))" } ?? ""),
                  "DOI: " + (fields.doi ?? L("없음", "none"))]
        var actions: [String] = []
        switch target {
        case .new(let record):
            let origin = record.origin == .crossref ? "Crossref" : record.origin == .catalog ? L("Mendeley 카탈로그", "the Mendeley catalog") : L("직접 입력", "typed by you")
            lines += [L("항목: 새 항목 (서지: \(origin))", "Item: new (record from \(origin))"), L("다른 PDF: 없음", "Other PDF: none")]
            actions = [L("새 항목 만들기", "create the item"), L("이 PDF 붙이기", "attach this PDF")]
        case .existing:
            lines.append(L("항목: 기존 항목 ", "Item: existing ") + (item?.line ?? ""))
            lines.append(other ? L("다른 PDF: 있음 — 저장하면 이 PDF를 하나 더 붙여요(다른 버전일 수 있어요). 기존 PDF는 그대로예요.",
                                   "Other PDF: yes — saving attaches this PDF as one more (it may be another version). The other PDF stays.")
                               : L("다른 PDF: 없음", "Other PDF: none"))
            actions = [other ? L("이 PDF를 하나 더 붙이기", "attach this PDF as one more") : L("이 PDF 붙이기", "attach this PDF")]
        }
        lines.append(L("폴더: ", "Folder: ") + (folder.map { L("\($0.name) (내 기존 폴더)", "\($0.name) (your existing folder)") } ?? L("넣지 않음", "none")))
        if let folder, !folder.containsTarget { actions.append(L("'\(folder.name)' 폴더에 넣기", "put it in '\(folder.name)'")) }
        lines.append(L("할 일: ", "Will do: ") + actions.joined(separator: ", "))
        lines.append(L("변경 전 → 변경 후", "Before → After"))
        if case .new = target {
            lines.append(L("• 서지 항목 없음 → 새 서지 항목", "• No library item → new library item"))
        }
        lines.append(L("• 이 PDF 없음 → \(file.lastPathComponent) 첨부", "• This PDF absent → attach \(file.lastPathComponent)"))
        if let folder {
            lines.append(folder.containsTarget
                ? L("• ‘\(folder.name)’에 이미 포함돼 있어요.", "• Already in ‘\(folder.name)’.")
                : L("• ‘\(folder.name)’에 이 항목 없음 → 폴더에 추가", "• Item absent from ‘\(folder.name)’ → add it to the folder"))
        }
        // The save covers only the folder change shown in the preview.
        let folderToAdd = folder.flatMap { $0.containsTarget ? nil : $0.id }
        var save = MendeleySave(file: file, sha1: pdf.sha1, profile: profile, target: target, folder: folderToAdd, addPDF: other)
        save.generation = plan.generation
        plan.save = save
        return finish(.ready)
    }

    /// nil while the plan still holds: Mendeley and saving on, the same login, the file's bytes unchanged. Else why to check again.
    public func current(_ plan: MendeleyPlan) -> String? {
        guard Self.isOn(), Self.savesPDFs() else { return L("Mendeley 저장이 꺼졌어요.", "Saving to Mendeley was switched off.") }
        guard active, loginGeneration == plan.generation else { return Self.switched }
        guard let data = try? Data(contentsOf: plan.file), Self.sha1(data) == plan.sha1 else {
            return L("확인한 뒤 PDF 파일이 바뀌었거나 없어졌어요.", "The PDF changed or is gone since it was checked.")
        }
        return nil
    }

    /// One save's outcome for the chat, step by step, and what a retry would do.
    public static func report(_ saved: MendeleySaved) -> String {
        // Stopped before anything went out: nothing to list. Stopped after a write (another account, switched off): what is in the library is said.
        let wrote = saved.steps.values.contains { if case .done = $0 { return true }; if case .unclear = $0 { return true }; return false }
        if let problem = saved.problem, !wrote { return L("저장하지 않았어요: ", "Nothing was saved: ") + problem }
        let names: [MendeleySaved.Step: String] = [.document: L("항목", "Item"), .file: "PDF", .folder: L("폴더", "Folder")]
        var lines: [String] = [], finished = true, asks = false
        for step in MendeleySaved.Step.allCases {
            guard let outcome = saved.steps[step] else { continue }
            let text: String
            switch outcome {
            case .done: text = L("완료", "done")
            case .skipped(let why): text = L("이미 있음 (", "already there (") + why + ")"
            case .failed(let why): text = L("실패: ", "failed: ") + why; finished = false
            case .unclear(let why): text = L("확인 중: ", "unclear: ") + why; finished = false
            case .confirm(let why): text = L("확인 필요: ", "needs a check: ") + why; finished = false; asks = true
            case .waiting: text = L("대기 (앞 단계가 끝나지 않았어요)", "waiting (an earlier step did not finish)"); finished = false
            }
            lines.append("- \(names[step]!): " + text)
        }
        if let document = saved.document { lines.append(L("항목 id: ", "Item id: ") + document) }
        let head = finished && saved.problem == nil ? L("Mendeley 저장 완료", "Saved to Mendeley") : L("Mendeley 저장이 일부만 끝났어요", "The Mendeley save finished only in part")
        if let problem = saved.problem {
            lines.append(L("중단: ", "Stopped: ") + problem + L(" 완료된 단계는 라이브러리에 남아 있어요. 다시 확인해서 새로 저장해 주세요.",
                                                             " The finished steps stay in the library. Check again and save anew."))
        } else if !saved.retry.isEmpty {
            lines.append(L("다시 시도하면 끝난 단계는 건너뛰고 남은 단계(", "Trying again skips what is done and finishes the rest (")
                         + saved.retry.map { names[$0]! }.joined(separator: ", ") + L(")만 해요.", ")."))
        } else if asks {
            lines.append(L("라이브러리가 확인한 때와 달라요. 다시 확인해서 새로 저장해 주세요.", "The library is not as it was checked. Check again and save anew."))
        }
        return ([head] + lines).joined(separator: "\n")
    }

    static func recordLine(_ record: MendeleyBib.Record) -> String {
        let people = record.authors.prefix(3).map { $0.first.isEmpty ? $0.last : "\($0.last), \($0.first.prefix(1))." }.joined(separator: "; ")
            + (record.authors.count > 3 ? " et al." : "")
        var text = (people.isEmpty ? "" : people + " ") + (record.year.map { "(\($0)) " } ?? "") + record.title
        if let source = record.source { text += ". " + source }
        if let doi = record.doi { text += " · doi:" + doi } else if let arxiv = record.arxiv { text += " · arXiv:" + arxiv }
        let origin = record.origin == .crossref ? "Crossref" : record.origin == .catalog ? "Mendeley catalog" : L("직접 입력", "typed")
        let marks = MendeleyBib.Field.allCases.compactMap { field -> String? in
            guard let agreement = record.agreement[field], agreement != .same, agreement != .unknown else { return nil }
            let name = [MendeleyBib.Field.title: L("제목", "title"), .firstAuthor: L("첫 저자", "first author"), .year: L("연도", "year"), .doi: "DOI"][field]!
            return name + (agreement == .near ? L(" 비슷함", " near") : L(" 다름", " differs"))
        }
        if !record.preprintOf.isEmpty { text += L(" · 프리프린트", " · preprint") }
        return text + " [" + ([origin] + marks).joined(separator: ", ") + "]"
    }

    static func reason(_ why: MendeleyBib.Reason) -> String {
        switch why {
        case .wrongDOI: return L("파일의 DOI가 다른 논문을 가리키거나 어디에도 없어요. 맞는 것을 골라 주세요:", "The file's DOI names another paper or no index knows it. Pick the right one:")
        case .similar: return L("비슷한 논문이 여러 개예요. 맞는 것을 골라 주세요:", "Several similar papers fit. Pick the right one:")
        case .unverified: return L("검색 결과가 하나지만 DOI·연도로 확인하지 못했어요. 맞으면 골라 주세요:", "One search hit, but no DOI or year confirms it. Pick it if it is right:")
        case .versions: return L("프리프린트와 출판본이 있어요. 이 PDF가 어느 쪽인지 골라 주세요:", "There is a preprint and a published version. Pick which this PDF is:")
        }
    }

    static func review(_ why: MendeleyPDF.Review) -> String {
        switch why {
        case .identify: return L("파일만으로는 어떤 논문인지 알 수 없어요. 라이브러리의 비슷한 항목:", "The file does not say which paper it is. Similar items in the library:")
        case .conflictingDOI: return L("같은 제목이 다른 DOI로 라이브러리에 있어요(저자 버전과 출판본일 수 있어요). 그 항목에 붙이려면 골라 주세요:",
                                       "The same title is in the library under another DOI (an author's version and the published one?). Pick it to attach the PDF there:")
        case .similar: return L("라이브러리에 비슷한 항목이 있어요. 같은 논문이면 골라 주세요:", "The library has a similar item. Pick it if it is the same paper:")
        case .multiple: return L("라이브러리에 맞는 항목이 여러 개예요. 하나를 골라 주세요:", "Several library items fit. Pick one:")
        case .lookupFailed(let why): return why
        }
    }

    /// "Last, First" or "First Last" as typed.
    static func author(_ name: String) -> MendeleyBib.Author {
        let name = squeeze(name)
        if let comma = name.firstIndex(of: ",") {
            return .init(first: squeeze(String(name[name.index(after: comma)...])), last: squeeze(String(name[..<comma])))
        }
        var words = name.split(separator: " ").map(String.init)
        let last = words.popLast() ?? name
        return .init(first: words.joined(separator: " "), last: last)
    }
}
