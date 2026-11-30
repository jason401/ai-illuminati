import Foundation
import CryptoKit
import AIAccounts
import AILocalization

// Putting a chat's PDF into Mendeley, step 3 of 4: the writes, and only what the user confirmed in the open save request
// (step 4 asks): a new item from the looked-up record (POST /documents), the PDF's very bytes on it (POST /files with a
// Link to the item), the item into one existing folder (POST /folders/{id}/documents). Nothing is deleted, overwritten or
// renamed, no item's metadata is changed, no folder is made, and the user's file is only read. Every write comes right
// after a fresh read that shows it is still missing, so an answer lost on the way (a timeout, a dropped connection) is
// settled by looking, never by sending again on a guess (and not seeing it right away is no proof: a write with no
// answer is sent again only when a full read still misses it long past any time-out). One save at a time per Mendeley profile on this Mac (a file
// lock), and what each step reached is kept per profile: a retry or a restart skips what is done, another account never
// sees it. The login is Mendeley.swift's, unchanged.

/// A save the user confirmed: the file with the bytes they saw (`sha1`), the profile it was checked in (`profileID()`),
/// the item (a new record, or an existing document's id), an existing folder or none, and whether a PDF may go onto an
/// item that already has another one (asked in step 4). No file: only the record (tools 5/7, `mendeley_reference_add`); a
/// reference save with a file is the free PDF 7/7 fetched into the chat folder, written under `mendeley_reference_add` too.
public struct MendeleySave: Equatable {
    public enum Target: Equatable { case new(MendeleyBib.Record), existing(String) }
    public let file: URL?, sha1: String?, profile: String, target: Target, folder: String?, addPDF: Bool
    public init(file: URL?, sha1: String?, profile: String, target: Target, folder: String? = nil, addPDF: Bool = false) {
        self.file = file; self.sha1 = sha1?.lowercased(); self.profile = profile; self.target = target; self.folder = folder; self.addPDF = addPDF
    }
    var generation: Int?   // Chat saves keep the login from the preview.
    var besideSimilar = false   // a reference save: the user picked "a new item" over a similar library item
    var reference = false       // made by mendeley_reference_check (with or without a fetched PDF)
    var checkedDocument: Mendeley.Expected?   // identity shown in a preview for an existing item
    /// The write tool whose rule and switch the save goes by.
    var tool: String { file == nil || reference ? Mendeley.referenceAddTool : Mendeley.saveTool }

    /// One save: these bytes for this item. Folders are steps of it. With no file, or a reference save with its fetched PDF:
    /// the paper, so the same paper asked for twice (another check, another save id, with or without a PDF) shares one
    /// progress and one item; the PDF step is then kept per bytes (`fileMark`).
    var key: String {
        guard let sha1, file != nil, !reference else {
            if case .existing(let id) = target { return "ref|doc:" + id }
            guard case .new(let record) = target else { return "ref|" }
            return "ref|" + Mendeley.referenceKey(record)
        }
        switch target {
        case .existing(let id): return sha1 + "|doc:" + id
        case .new(let record):
            return sha1 + "|new:" + (record.doi.flatMap(Mendeley.doi) ?? record.arxiv.map { "arxiv:" + $0 } ?? Mendeley.titleKey(record.title))
        }
    }
    /// The progress mark of the PDF step: per bytes when the key is the paper's.
    var fileMark: String { reference ? sha1.map { "file:" + $0 } ?? "file" : "file" }
}

/// What one run of a save did, step by step.
public struct MendeleySaved: Equatable {
    public enum Step: String, CaseIterable { case document, file, folder }
    public enum Outcome: Equatable {
        case done              // written now (or a lost answer that a read then found in the library)
        case skipped(String)   // already there: an earlier run, the same item or the same bytes
        case failed(String)    // not written; asking again is safe
        case unclear(String)   // sent, and no read could tell yet whether it arrived: next time it is looked for first
        case confirm(String)   // the library is not what the user confirmed (another PDF, a similar item, no such folder)
        case waiting           // not tried: an earlier step did not finish
    }
    public internal(set) var document: String?
    public internal(set) var steps: [Step: Outcome] = [:]
    public internal(set) var problem: String?   // nothing was tried (the file changed, another account, switched off)

    /// The steps a retry may finish: failed or unclear ones, and those waiting on them; none waiting while one needs the user.
    public var retry: [Step] {
        let blocked = steps.values.contains { if case .confirm = $0 { return true }; return false }
        return Step.allCases.filter { step in
            switch steps[step] {
            case .failed?, .unclear?: return true
            case .waiting?: return !blocked
            default: return false
            }
        }
    }
}

extension Mendeley {
    static let profileType = "application/vnd.mendeley-profiles.1+json"

    /// The signed-in profile's id; a save names the profile it was confirmed in. Never on the main thread.
    public func profileID() throws -> String {
        guard let id = try get("/profiles/me", accept: Self.profileType).json?["id"] as? String, Self.safeID(id) else {
            throw MCPSession.Failure(message: "Mendeley sent no profile.")
        }
        return id
    }

    /// Runs a confirmed save; what an earlier run finished is skipped. `still` is asked again right before every write (the
    /// caller's own rules: the chat may still save); a reason from it, or saving switched off, stops that write. Never on the main thread.
    public func register(_ save: MendeleySave, still: @escaping () -> String? = { nil }) -> MendeleySaved {
        var saved = MendeleySaved()
        func stop(_ text: String) -> MendeleySaved { saved.problem = text; return saved }
        guard Self.isOn() else { return stop(L("Mendeley가 꺼져 있어요.", "Mendeley is switched off.")) }
        let off = save.tool == Self.referenceAddTool ? L("Mendeley 서지 등록이 꺼져 있어요.", "Adding records to Mendeley is switched off.")
            : L("Mendeley PDF 저장이 꺼져 있어요.", "Saving PDFs to Mendeley is switched off.")
        guard Self.saves(save.tool) else { return stop(off) }
        guard active else { return stop(L("Mendeley에 로그인되어 있지 않아요.", "Not signed in to Mendeley.")) }
        var ids = [save.profile] + [save.folder].compactMap { $0 }
        if case .existing(let id) = save.target { ids.append(id) }
        guard ids.allSatisfy(Self.safeID) else { return stop("Not a Mendeley id.") }
        // The bytes the user confirmed, read once and sent as read.
        var data: Data?
        if let file = save.file {
            guard let read = try? Data(contentsOf: file), Self.sha1(read) == save.sha1 else {
                return stop(L("확인한 뒤 PDF 파일이 바뀌었거나 없어졌어요. 다시 확인해 주세요.", "The PDF changed or is gone since it was confirmed. Check it again."))
            }
            data = read
        }
        // The login the profile is read with; a sign-in after this (another account) stops every write and every progress note.
        let pin = save.generation ?? loginGeneration
        guard loginGeneration == pin else { return stop(Self.switched) }
        // The lock and reads can take time. Re-check the PDF-specific access immediately before writing; a record with its
        // fetched PDF goes by mendeley_reference_add, and saving PDFs blocked meanwhile stops it too.
        let gate = { () -> String? in
            guard Self.isOn(), Self.saves(save.tool) else { return off }
            if save.file != nil, save.tool != Self.saveTool, !Self.saves(Self.saveTool) { return L("Mendeley PDF 저장이 차단됐어요.", "Saving PDFs to Mendeley was blocked.") }
            return still()
        }
        let profile: String
        do { profile = try profileID() } catch {
            saved.steps[.document] = .failed(Self.message(error)); saved.steps[.file] = save.file == nil ? .skipped(Self.noPDF) : .waiting
            if save.folder != nil { saved.steps[.folder] = .waiting }
            return saved
        }
        guard profile == save.profile, loginGeneration == pin else { return stop(Self.switched) }
        guard let log = SaveLog(profile: profile), var result = log.locked({ write(save, data: data, log: log, pin: pin, gate: gate) }) else {
            return stop(L("등록 상태를 저장할 곳을 열지 못했어요.", "Could not open the save progress."))
        }
        if loginGeneration != pin {
            // Reads after the switch saw the other library: only writes that went out under this login are kept as they are.
            result.problem = Self.switched
            for (step, outcome) in result.steps {
                switch outcome { case .done, .unclear: break; default: result.steps[step] = .failed(Self.switched) }
            }
        } else if result.problem == nil, !result.retry.isEmpty, let why = gate() {
            result.problem = why   // a retry waits for the user to check again, not for the same id
        }
        return result
    }

    static var switched: String {
        L("다른 Mendeley 계정으로 바뀌었어요. 이 계정에서 다시 확인해 주세요.", "Another Mendeley account is signed in now. Check the save again in this account.")
    }
    static var notYet: String {
        L(" 보낸 지 얼마 안 돼서 아직 반영 중일 수 있어요. 다시 보내지 않고 나중에 다시 찾아봐요.",
          " It was sent a short while ago and may still be on its way, so it is not sent again; it is looked for again later.")
    }

    // Under the profile's lock: the progress is read again here, so a save that waited sees what the other one did.
    private func write(_ save: MendeleySave, data: Data?, log: SaveLog, pin: Int, gate: () -> String?) -> MendeleySaved {
        var saved = MendeleySaved(), entry = log.entry(save)
        // Nothing goes into this profile's progress once another account is signed in.
        @discardableResult func keep(_ change: (inout SaveLog.Entry) -> Void) -> Bool {
            guard loginGeneration == pin else { return false }
            change(&entry); return log.put(save.key, entry)
        }
        func sending(_ mark: String) -> Bool { keep { $0.marks[mark] = .sending; $0.sent[mark] = SaveLog.clock() } }
        let unsaved = L("진행 상태를 저장하지 못해 쓰지 않았어요.", "Could not save the progress, so nothing was written.")
        let changedDocument = L("확인한 뒤 대상 항목의 서지 정보가 바뀌었어요. 다시 확인해 주세요.",
                                "The target item's bibliographic identity changed. Check it again.")
        func matchesDocument(_ id: String) throws -> Bool {
            if let checked = save.checkedDocument { return try expected(document: id) == checked }
            if save.reference, case .new(let record) = save.target {
                return try matchesReference(record, document: id)
            }
            return true
        }

        // 1. The item.
        var document: String?, attached = false
        switch save.target {
        case .existing(let id):
            switch exists("/documents/" + id, accept: Self.documentType) {
            case .yes:
                do {
                    if try matchesDocument(id) {
                        document = id; saved.steps[.document] = .skipped(L("기존 항목", "the existing item"))
                    } else { saved.steps[.document] = .confirm(changedDocument) }
                } catch { saved.steps[.document] = .failed(Self.message(error)) }
            case .no: saved.steps[.document] = .confirm(L("그 항목이 라이브러리에 없어요.", "That item is not in the library."))
            case .unknown(let why): saved.steps[.document] = .failed(why)
            }
        case .new(let record):
            let pdf: MendeleyPDF
            if let data {
                guard let read = Self.identify(data) else { saved.problem = L("PDF가 아니에요.", "Not a PDF."); return saved }
                pdf = read
            } else { pdf = .bibliographic }
            let files = data != nil && !save.reference, paperKeyed = !files
            let body = (try? JSONSerialization.data(withJSONObject: record.document, options: [.sortedKeys])) ?? Data()
            let confirmed = Self.sha1(body)   // the record the user confirmed: an item kept for another one is checked again
            // The item this save is on; the PDF and folder marks were for another item, so they start again.
            func adopt(_ id: String) {
                keep {
                    if $0.document != id { $0.marks = [:]; $0.sent = [:]; $0.file = nil; $0.fileIDs = nil }
                    $0.document = id; $0.record = confirmed; $0.marks["document"] = .done
                }
            }
            var fresh = true
            // When the progress key is the paper, the item made for it stands even when the record sent differed
            // (another link in websites): it is asked for directly, never added twice while the list lags.
            if entry.marks["document"] == .done, let made = entry.document, entry.record == confirmed || paperKeyed {
                fresh = false
                switch exists("/documents/" + made, accept: Self.documentType) {
                case .yes:
                    do {
                        if try matchesDocument(made) {
                            document = made; saved.steps[.document] = .skipped(L("이전에 만든 항목", "the item an earlier run made"))
                        } else {
                            keep { $0 = SaveLog.Entry() }; fresh = true
                        }
                    } catch { saved.steps[.document] = .failed(Self.message(error)) }
                case .no where paperKeyed:
                    // Trashed or deleted since: a reference is looked for again and may be added anew.
                    keep { $0 = SaveLog.Entry() }; fresh = true
                case .no: saved.steps[.document] = .confirm(L("이전에 만든 항목이 라이브러리에 없어요.", "The item an earlier run made is not in the library."))
                case .unknown(let why): saved.steps[.document] = .failed(why)
                }
            }
            if fresh {
                let sent = entry.marks["document"] == .sending, landing = entry.landing("document")
                // The user chose a new item beside a similar one: that one no longer stops the first send (never a resend).
                var found = look(pdf, record, files: files)
                if save.besideSimilar, entry.marks["document"] == nil, case .differs(_, true) = found { found = .absent }
                switch found {
                case .found(let id, let hasBytes):
                    adopt(id); document = id; attached = hasBytes
                    saved.steps[.document] = sent ? .done : .skipped(L("라이브러리에 이미 있는 같은 항목", "the same item, already in the library"))
                case .differs(let why, _): saved.steps[.document] = sent ? .unclear(why) : .confirm(why)
                case .unsure(let why): saved.steps[.document] = sent ? .unclear(why) : .failed(why)
                case .absent where landing:
                    saved.steps[.document] = .unclear(L("라이브러리에 아직 없어요.", "Not in the library yet.") + Self.notYet)
                case .absent:
                    guard sending("document") else { saved.steps[.document] = .failed(unsaved); break }
                    let answer = send(method: .post, path: "/documents", body: body, headers: ["Content-Type": Self.documentType, "Accept": Self.documentType],
                                      tool: save.tool, pin: pin, gate: gate)
                    if case .answered(let reply) = answer, (200...299).contains(reply.status), let id = reply.json?["id"] as? String, Self.safeID(id) {
                        adopt(id); document = id; saved.steps[.document] = .done
                    } else if let refused = answer.refused {
                        keep { $0.marks["document"] = nil }
                        saved.steps[.document] = .failed(refused)
                    } else {
                        // Whether it arrived is looked up, never sent again on a guess; not seen yet is not "never arrived".
                        switch look(pdf, record, files: files) {
                        case .found(let id, let hasBytes): adopt(id); document = id; attached = hasBytes; saved.steps[.document] = .done
                        case .absent where answer.mayLand: saved.steps[.document] = .unclear(answer.lost + Self.notYet)
                        case .absent:
                            keep { $0.marks["document"] = nil }
                            saved.steps[.document] = .failed(answer.lost + L(" 라이브러리에 없어서 다시 시도해도 돼요.", " It is not in the library, so trying again is safe."))
                        case .differs(let why, _), .unsure(let why): saved.steps[.document] = .unclear(answer.lost + " " + why)
                        }
                    }
                }
            }
        }
        saved.document = document

        // 2. The PDF on it, and 3. the folder (tried even when the PDF failed; not while the PDF needs the user).
        // A step an earlier run of this save finished is not sent again, even while the latest list does not show it yet.
        guard let document else {
            saved.steps[.file] = save.file == nil ? .skipped(Self.noPDF) : .waiting
            if save.folder != nil { saved.steps[.folder] = .waiting }
            return saved
        }
        if let file = save.file, let data, let sha1 = save.sha1 {
            if entry.marks[save.fileMark] == .done {
                saved.steps[.file] = .skipped(L("이전 실행에서 PDF를 붙였어요.", "An earlier run attached the PDF."))
            } else if attached {
                keep { $0.marks[save.fileMark] = .done }
                saved.steps[.file] = .skipped(L("같은 PDF가 이미 붙어 있어요.", "The same PDF is attached already."))
            } else {
                saved.steps[.file] = attach(file, sha1, data, addPDF: save.addPDF, to: document, mark: save.fileMark, tool: save.tool, entry: entry, pin: pin, gate: gate,
                                            verify: { try matchesDocument(document) }, changedDocument: changedDocument,
                                            keep: keep, sending: sending, unsaved: unsaved)
            }
        } else {
            saved.steps[.file] = .skipped(Self.noPDF)
        }
        if let folder = save.folder {
            if case .confirm? = saved.steps[.file] { saved.steps[.folder] = .waiting; return saved }
            saved.steps[.folder] = entry.marks["folder:" + folder] == .done ? .skipped(L("이전 실행에서 폴더에 넣었어요.", "An earlier run put it in the folder."))
                : place(document, in: folder, tool: save.tool, entry: entry, pin: pin, gate: gate, keep: keep, sending: sending, unsaved: unsaved)
        }
        return saved
    }

    private func attach(_ file: URL, _ sha1: String, _ data: Data, addPDF: Bool, to document: String, mark: String, tool: String, entry: SaveLog.Entry, pin: Int, gate: () -> String?,
                        verify: () throws -> Bool, changedDocument: String,
                        keep: ((inout SaveLog.Entry) -> Void) -> Bool, sending: (String) -> Bool, unsaved: String) -> MendeleySaved.Outcome {
        let sent = entry.marks[mark] == .sending
        // The latest lists right before the write: the item's files, and the same bytes anywhere.
        func mine() throws -> [[String: Any]] {
            try whole("/files", ["document_id": document], accept: Self.fileType).filter { $0["document_id"] as? String == document }
        }
        func has(_ files: [[String: Any]]) -> Bool { files.contains { ($0["filehash"] as? String)?.lowercased() == sha1 } }
        let theirs: [[String: Any]], all: [[String: Any]]
        do {
            // The item's files from both lists: one may show a file the other does not yet.
            let listed = try mine(); all = try whole("/files", ["limit": "500"], accept: Self.fileType)
            theirs = listed + all.filter { $0["document_id"] as? String == document }
            guard try verify() else { return .confirm(changedDocument) }
        } catch {
            return sent ? .unclear(Self.message(error)) : .failed(Self.message(error))
        }
        if has(theirs) {
            _ = keep { $0.marks[mark] = .done }
            return sent ? .done : .skipped(L("이 PDF가 이미 붙어 있어요.", "This PDF is attached already."))
        }
        if entry.landing(mark) { return .unclear(L("항목에 아직 PDF가 없어요.", "The PDF is not on the item yet.") + Self.notYet) }
        if let elsewhere = all.first(where: { has([$0]) })?["document_id"] as? String {
            return .confirm(L("같은 PDF가 다른 항목에 붙어 있어요: ", "The same PDF is attached to another item: ") + elsewhere)
        }
        if theirs.contains(where: Self.isPDF), !addPDF {
            return .confirm(L("이 항목에는 다른 PDF가 있어요. 하나 더 붙이려면 확인이 필요해요.", "This item has another PDF; adding one more needs a confirmation."))
        }
        guard sending(mark) else { return .failed(unsaved) }
        let answer = send(method: .post, path: "/files", body: data, headers: ["Content-Type": "application/pdf", "Accept": Self.fileType,
                                                          "Content-Disposition": Self.disposition(file.lastPathComponent),
                                                          "Link": "<\(Self.api.absoluteString)/documents/\(document)>; rel=\"document\""], timeout: 120,
                          tool: tool, pin: pin, gate: gate)
        if case .answered(let reply) = answer, (200...299).contains(reply.status) {
            _ = keep { $0.marks[mark] = .done; $0.setFileID(reply.json?["id"] as? String, mark: mark) }
            return .done
        }
        if let refused = answer.refused { _ = keep { $0.marks[mark] = nil }; return .failed(refused) }
        guard let again = try? mine() else { return .unclear(answer.lost) }
        if has(again) { _ = keep { $0.marks[mark] = .done }; return .done }
        if answer.mayLand { return .unclear(answer.lost + Self.notYet) }
        _ = keep { $0.marks[mark] = nil }
        return .failed(answer.lost + L(" 항목에 붙지 않아서 다시 시도해도 돼요.", " It is not on the item, so trying again is safe."))
    }

    private func place(_ document: String, in folder: String, tool: String, entry: SaveLog.Entry, pin: Int, gate: () -> String?,
                       keep: ((inout SaveLog.Entry) -> Void) -> Bool, sending: (String) -> Bool, unsaved: String) -> MendeleySaved.Outcome {
        let mark = "folder:" + folder, sent = entry.marks[mark] == .sending
        // Only one of the user's own folders: the profile's folder list, and none that belongs to a group.
        let own: [[String: Any]]
        do { own = try whole("/folders", ["limit": "500"], accept: Self.folderType) } catch {
            return sent ? .unclear(Self.message(error)) : .failed(Self.message(error))
        }
        guard let found = own.first(where: { $0["id"] as? String == folder }) else {
            return .confirm(L("내 폴더 중에 그 폴더가 없어요. 폴더는 새로 만들지 않아요.", "That folder is not one of your folders; no folder is made."))
        }
        if let group = found["group_id"] as? String, !group.isEmpty {
            return .confirm(L("그룹 폴더예요. 내 개인 폴더에만 넣어요.", "That is a group folder; only your own folders are used."))
        }
        func members() throws -> Set<String> {
            Set(try whole("/folders/\(folder)/documents", ["limit": "500"], accept: Self.documentType).compactMap { $0["id"] as? String })
        }
        let now: Set<String>
        do { now = try members() } catch { return sent ? .unclear(Self.message(error)) : .failed(Self.message(error)) }
        if now.contains(document) {
            _ = keep { $0.marks[mark] = .done }
            return sent ? .done : .skipped(L("이미 그 폴더에 있어요.", "Already in that folder."))
        }
        if entry.landing(mark) { return .unclear(L("폴더에 아직 없어요.", "Not in the folder yet.") + Self.notYet) }
        guard sending(mark) else { return .failed(unsaved) }
        let body = (try? JSONSerialization.data(withJSONObject: ["id": document])) ?? Data()
        let answer = send(method: .post, path: "/folders/\(folder)/documents", body: body, headers: ["Content-Type": Self.documentType],
                          tool: tool, pin: pin, gate: gate)
        if case .answered(let reply) = answer, (200...299).contains(reply.status) { _ = keep { $0.marks[mark] = .done }; return .done }
        if let refused = answer.refused { _ = keep { $0.marks[mark] = nil }; return .failed(refused) }
        guard let again = try? members() else { return .unclear(answer.lost) }
        if again.contains(document) { _ = keep { $0.marks[mark] = .done }; return .done }
        if answer.mayLand { return .unclear(answer.lost + Self.notYet) }
        _ = keep { $0.marks[mark] = nil }
        return .failed(answer.lost + L(" 폴더에 없어서 다시 시도해도 돼요.", " It is not in the folder, so trying again is safe."))
    }

    // MARK: Reads before and after a write

    enum Look { case found(String, attached: Bool), absent, differs(String, similar: Bool), unsure(String) }

    /// The library read whole now for the record's paper (step 1's comparison): the one same item and whether these bytes
    /// are on it, none, something the user must look at, or no answer. `files: false`: a record alone, the file list not read.
    func look(_ pdf: MendeleyPDF, _ record: MendeleyBib.Record, files: Bool = true) -> Look {
        switch recheck(pdf, with: record, files: files) {
        case .newCandidate: return .absent
        case .existingWithoutPDF(let match): return .found(match.document, attached: false)
        case .sameAttachment(let match): return .found(match.document, attached: true)
        case .existingWithOtherPDF(let match):
            return .differs(L("같은 논문이 다른 PDF와 함께 이미 있어요: ", "The paper is in the library already with another PDF: ") + match.line, similar: false)
        case .needsReview(.lookupFailed(let why), _): return .unsure(why)
        case .needsReview(let reason, let matches):
            return .differs(L("라이브러리에 비슷한 항목이 있어요: ", "The library has a similar item: ") + matches.map(\.line).joined(separator: "; "),
                            similar: reason == .similar || reason == .conflictingDOI)
        case .notPDF: return .unsure("Not a PDF.")
        }
    }

    enum Presence { case yes, no, unknown(String) }

    func exists(_ path: String, accept: String) -> Presence {
        do { _ = try get(path, accept: accept); return .yes }
        catch let error as MCPSession.Failure where error.message.hasPrefix("Mendeley answered HTTP 404") { return .no }
        catch { return .unknown(Self.message(error)) }
    }

    // MARK: Writes (a 401 may be retried once with a fresh token from the pinned login).

    enum Answer {
        case answered(MCPHTTP.Reply), lost(String), notSent(String)
        /// Clearly not written: never sent, or turned away with a 4xx.
        var refused: String? {
            switch self {
            case .notSent(let why): return why
            case .answered(let reply) where (400...499).contains(reply.status):
                return "Mendeley answered HTTP \(reply.status)" + ((reply.json?["message"] as? String).map { ": " + $0 } ?? "")
            default: return nil
            }
        }
        /// May still be applied after this: no answer, a gateway's (502, 504: the server behind it may still be working), or a
        /// success without what it should carry. Any other 5xx is the server's own refusal, checked by one read.
        var mayLand: Bool {
            switch self {
            case .lost: return true
            case .answered(let reply): return [502, 504].contains(reply.status) || (200...299).contains(reply.status)
            case .notSent: return false
            }
        }
        var lost: String {
            switch self {
            case .lost(let why): return L("응답을 받지 못했어요: ", "No answer arrived: ") + why
            case .answered(let reply): return L("응답이 불분명해요", "The answer is unclear") + " (HTTP \(reply.status))."
            case .notSent(let why): return why
            }
        }
    }

    enum WriteMethod: String {
        case post = "POST", patch = "PATCH", delete = "DELETE"
    }

    func send(method: WriteMethod, path: String, body: Data? = nil, headers: [String: String] = [:],
              timeout: TimeInterval = 60, tool: String, pin: Int, gate: () -> String?) -> Answer {
        let url = Self.api.appendingPathComponent(path)
        guard let definition = Self.definition(tool), definition.kind != .read else {
            return .notSent(L("Mendeley 쓰기 도구가 아니에요.", "This is not a Mendeley write tool."))
        }
        func check() throws {
            guard Self.isOn(), definition.unblocked else {
                throw MCPSession.Failure(message: L("Mendeley 또는 이 쓰기 도구가 꺼졌어요.", "Mendeley or this write tool was switched off."))
            }
            if let why = gate() { throw MCPSession.Failure(message: why) }
            guard loginGeneration == pin else { throw MCPSession.Failure(message: Self.switched) }
        }
        var stale: String?
        for attempt in 0..<2 {
            let token: String
            do {
                try check()
                token = try access(stale: stale)
                try check()   // A token refresh or the gate can take time. Compare the login again before sending.
            } catch { return .notSent(Self.message(error)) }
            let reply: MCPHTTP.Reply
            do {
                var headers = headers
                headers["Authorization"] = "Bearer " + token
                reply = try MCPHTTP.send(url, method: method.rawValue, headers: headers, body: body, timeout: timeout)
            } catch { return .lost(Self.message(error)) }
            if reply.status == 401, attempt == 0 {
                stale = token
                continue
            }
            return .answered(reply)
        }
        return .notSent("Mendeley refused the login.")
    }


    // MARK: Small pieces

    static var noPDF: String { L("PDF 없음 (서지만 등록)", "no PDF (the record only)") }

    static func message(_ error: Error) -> String { (error as? MCPSession.Failure)?.message ?? error.localizedDescription }

    static func sha1(_ data: Data) -> String { Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// Content-Disposition for any file name: a plain ASCII `filename` (Latin letters for other scripts, `_` for what a
    /// quoted header value cannot hold) and the exact UTF-8 name as RFC 5987 `filename*`. The header stays ASCII.
    static func disposition(_ name: String) -> String {
        var name = String(name.precomposedStringWithCanonicalMapping.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.lowercased().hasSuffix(".pdf") { name += ".pdf" }
        if name == ".pdf" { name = "paper.pdf" }
        let latin = name.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? name
        let plain = String(String.UnicodeScalarView(latin.unicodeScalars.map { scalar in
            scalar.isASCII && scalar.value >= 0x20 && scalar.value < 0x7f && !"\"\\%".unicodeScalars.contains(scalar) ? scalar : "_"
        }))
        if plain == name { return "attachment; filename=\"\(plain)\"" }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$&+-.^_`|~")
        return "attachment; filename=\"\(plain)\"; filename*=UTF-8''" + (name.addingPercentEncoding(withAllowedCharacters: allowed) ?? plain)
    }
}

/// What each save reached, one owner-only file per Mendeley profile, with a lock file beside it.
final class SaveLog {
    enum Mark: String, Codable { case sending, done }   // sending: the write went out and no answer said it arrived
    struct Entry: Codable {
        var document: String?, file: String?, record: String?   // record: the confirmed record's hash, for an item this save made or found
        var fileIDs: [String: String]?
        var marks: [String: Mark] = [:], sent: [String: Double] = [:], at: Double = 0
        /// A write that went out a short while ago with no answer: it may still arrive, so not seeing it is no proof.
        func landing(_ mark: String) -> Bool { marks[mark] == .sending && SaveLog.clock() - (sent[mark] ?? 0) < SaveLog.settle }
        func fileID(_ mark: String) -> String? { mark == "file" ? file : fileIDs?[mark] }
        mutating func setFileID(_ id: String?, mark: String) {
            if mark == "file" { file = id; return }
            var ids = fileIDs ?? [:]
            ids[mark] = id
            fileIDs = ids.isEmpty ? nil : ids
        }
    }
    private struct Saved: Codable { var profile: String; var entries: [String: Entry] }
    static var folder: URL { URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("mendeley-saves") }
    static let keptFor: Double = 180 * 86400, settle: Double = 600   // settle: far past the longest request time-out (120 s)
    static var clock: () -> Double = { Date().timeIntervalSince1970 }
    let profile: String
    private let file: URL, lockFile: URL

    init?(profile: String) {
        guard Mendeley.safeID(profile) else { return nil }
        self.profile = profile
        file = Self.folder.appendingPathComponent(profile + ".json"); lockFile = Self.folder.appendingPathComponent(profile + ".lock")
        guard (try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else { return nil }
    }

    /// The body under the profile's lock: two saves on this Mac (threads or processes) never interleave. nil: no lock.
    func locked<T>(_ body: () -> T) -> T? {
        let handle = open(lockFile.path, O_CREAT | O_RDWR, 0o600)
        guard handle >= 0 else { return nil }
        defer { flock(handle, LOCK_UN); close(handle) }
        guard flock(handle, LOCK_EX) == 0 else { return nil }
        return body()
    }

    private func read() -> [String: Entry] {
        guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.profile == profile else { return [:] }
        return saved.entries
    }

    func entry(_ key: String) -> Entry { read()[key] ?? Entry() }

    // Builds before reference saves were keyed by paper stored their progress under the PDF hash. Read it under the
    // same lock so an outstanding send still has time to arrive. A check that now sees the document can also resume its PDF.
    func entry(_ save: MendeleySave) -> Entry {
        let all = read()
        var current = all[save.key] ?? Entry()
        guard save.reference else { return current }
        if case .new(let record) = save.target, current.marks["document"] == nil,
           let prior = previousDocument(record, save: save, entries: all) {
            current.document = prior.document; current.record = prior.record
            current.marks["document"] = prior.marks["document"]; current.sent["document"] = prior.sent["document"]
        }
        let document: String?
        if case .existing(let id) = save.target { document = id } else { document = current.document }
        if let document, let hash = save.sha1, current.marks[save.fileMark] == nil {
            for (key, prior) in all where prior.document == document || key.hasSuffix("|doc:" + document) {
                let mark = key.hasPrefix(hash + "|") ? "file" : save.fileMark
                guard let state = prior.marks[mark] else { continue }
                if current.marks[save.fileMark] == .done || (current.sent[save.fileMark] ?? 0) > (prior.sent[mark] ?? 0) && state != .done { continue }
                current.marks[save.fileMark] = state; current.sent[save.fileMark] = prior.sent[mark]
                current.setFileID(prior.fileID(mark), mark: save.fileMark)
            }
        }
        return current
    }

    private func previousDocument(_ record: MendeleyBib.Record, save: MendeleySave, entries: [String: Entry]) -> Entry? {
        if let identifier = record.doi.flatMap(Mendeley.doi) ?? record.arxiv.map({ "arxiv:" + $0 }) {
            return entries.filter { $0.key.hasSuffix("|new:" + identifier) && $0.value.marks["document"] != nil }.values.max {
                let firstDone = $0.marks["document"] == .done, secondDone = $1.marks["document"] == .done
                return firstDone == secondDone ? $0.at < $1.at : !firstDone
            }
        }
        // Older title keys were shared by first authors. Reuse a completed record only when its payload matches.
        let legacyTitle = entries["ref|" + Mendeley.referenceTitleKey(record)]
        let legacyFile = save.sha1.flatMap { entries[$0 + "|new:" + Mendeley.titleKey(record.title)] }
        let body = try? JSONSerialization.data(withJSONObject: record.document, options: [.sortedKeys])
        let confirmed = body.map(Mendeley.sha1)
        return [legacyTitle, legacyFile].compactMap { $0 }.first { $0.landing("document") || (confirmed != nil && $0.record == confirmed) }
    }

    func put(_ key: String, _ entry: Entry) -> Bool {
        let now = Self.clock()
        var all = read().filter { now - $0.value.at < Self.keptFor }
        var entry = entry; entry.at = now; all[key] = entry
        return write(all)
    }

    private func write(_ all: [String: Entry]) -> Bool {
        guard let data = try? JSONEncoder().encode(Saved(profile: profile, entries: all)), (try? data.write(to: file, options: .atomic)) != nil else { return false }
        chmod(file.path, 0o600)
        return true
    }

    /// After an item is trashed or deleted: every profile's entries on it on this Mac are dropped, so a later save never takes
    /// it for "the item an earlier run made". After only one of its files (`file`): just the PDF step of the saves that sent
    /// that file (its id, or its bytes' hash in the key or mark); another PDF's step stays. Gives the file ids.
    @discardableResult static func forget(document: String, file only: (id: String, hash: String?)? = nil) -> [String] {
        var files: [String] = []
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".json") {
            guard let log = SaveLog(profile: String(name.dropLast(5))) else { continue }
            _ = log.locked {
                var all = log.read(), touched = false
                // A save on an existing item keeps its id only in the key.
                for (key, entry) in all where entry.document == document || key.hasSuffix("|doc:" + document) {
                    if let only {
                        let marks = entry.marks.keys.filter { mark in
                            guard mark == "file" || mark.hasPrefix("file:") else { return false }
                            return entry.fileID(mark) == only.id || only.hash.map {
                                mark == "file" ? key.hasPrefix($0 + "|") : mark == "file:" + $0
                            } == true
                        }
                        guard !marks.isEmpty else { continue }
                        var kept = entry
                        for mark in marks {
                            kept.marks[mark] = nil; kept.sent[mark] = nil; kept.setFileID(nil, mark: mark)
                        }
                        all[key] = kept
                    } else {
                        if let file = entry.file { files.append(file) }
                        files += entry.fileIDs.map { Array($0.values) } ?? []
                        all[key] = nil
                    }
                    touched = true
                }
                if touched { _ = log.write(all) }
            }
        }
        return files
    }
}
