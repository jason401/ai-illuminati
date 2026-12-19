import Foundation
import AILocalization
import AIWorkspace
import AIRuntime
import AIProjects
import AIIntegrations

// The chat adds attachment access and approval cards to the tools defined by AIIntegrations.
final class MendeleyTools: ToolProvider {
    static let shared = MendeleyTools()
    static let checkName = Mendeley.checkTool, saveName = Mendeley.saveTool
    static let referenceCheckName = Mendeley.referenceCheckTool, referenceAddName = Mendeley.referenceAddTool
    /// The chat's approval card (tests replace it); unanswered for approvalWait is no.
    static var approve: (ProjectApproval) -> AskLink.Outcome = { request in
        ProjectCenter.shared.decision(request, token: DebateCancellation(), deadline: Date().addingTimeInterval(approvalWait))
    }
    static var approvalWait: TimeInterval = 300
    static func allowed(_ answer: AskLink.Outcome) -> Bool { answer == .allowed || answer == .autoAllowed }
    // A card that did not allow: a refusal keeps its own words, a timeout says nobody answered.
    static func notApproved(_ answer: AskLink.Outcome, refused: String) -> String {
        answer == .timedOut ? L("\(Int(approvalWait))초 안에 승인 카드에 답이 없어서 하지 않았어요. 아무것도 바꾸지 않았어요.",
                                "No answer to the approval card in \(Int(approvalWait)) seconds, so nothing was done or changed.") : refused
    }

    // busy: a call holds it (card open or writing); a second call with the same id is turned away.
    private struct Pending { let plan: MendeleyPlan; let room: UUID; let asker: String?; let made: Date; var tries = 0, busy = false }
    private let lock = NSLock()
    private var pending: [String: Pending] = [:]
    // A record (and its free PDF): bound to the chat, the AI and the paper the input names (`key`), not to an attachment;
    // a fetched PDF to its place in the chat folder's downloads/mendeley and its SHA-1 (the plan's `file`, `sha1`).
    private struct ReferencePending { let plan: MendeleyReferencePlan; let room: UUID; let asker: String?; let made: Date; var tries = 0, busy = false }
    private var references: [String: ReferencePending] = [:]

    var active: Bool { Mendeley.shared.active }
    func tools() -> [[String: Any]] { Mendeley.shared.tools(for: nil) }
    func tools(context: ToolContext) -> [[String: Any]] {
        let enterprise = ExternalMCP.isEnterprise(context.room)
        let list = Mendeley.shared.tools(for: context.asker, member: context.origin == .member, enterprise: enterprise)
        guard enterprise else { return list }
        return list.map { tool in
            var copy = tool
            copy["description"] = ExternalMCP.enterpriseNote + (tool["description"] as? String ?? "")
            return copy
        }
    }

    private func available(_ name: String, _ context: ToolContext) -> Mendeley.Tool? {
        Mendeley.shared.availableTool(name, for: context.asker, member: context.origin == .member, enterprise: ExternalMCP.isEnterprise(context.room))
    }

    func call(_ name: String, _ arguments: [String: Any], context: ToolContext) -> [String: Any] {
        let unavailable = L("이 채팅에서 \(name)을 쓸 수 없어요.", "\(name) is unavailable in this chat.")
        guard let tool = available(name, context) else { return ToolHub.failure(unavailable) }
        if name == Self.saveName { return save(arguments, context, tool: tool) }
        if name == Self.referenceAddName { return referenceAdd(arguments, context, tool: tool) }
        if Mendeley.folderTools.contains(name) {
            let plan = Mendeley.shared.folderPlan(name, arguments)
            return planned(name, context, tool: tool, ready: plan.ready, title: plan.title, preview: plan.preview) { Mendeley.shared.folderApply(plan, still: $0) }
        }
        if Mendeley.documentTools.contains(name) {
            let plan = Mendeley.shared.documentPlan(name, arguments)
            return planned(name, context, tool: tool, ready: plan.ready, title: plan.title, preview: plan.preview) { Mendeley.shared.documentApply(plan, still: $0) }
        }
        if Mendeley.annotationTools.contains(name) {
            let plan = Mendeley.shared.annotationPlan(name, arguments)
            return planned(name, context, tool: tool, ready: plan.ready, title: plan.title, preview: plan.preview) { Mendeley.shared.annotationApply(plan, still: $0) }
        }
        guard tool.kind == .read else { return ToolHub.failure(unavailable) }
        if Mendeley.rule(name) == .ask {
            let detail = (try? JSONSerialization.data(withJSONObject: arguments, options: [.prettyPrinted, .sortedKeys]))
                .map { String(decoding: $0, as: UTF8.self) } ?? ""
            let request = Self.approvalRequest(name, kind: tool.kind, context: context,
                                               title: L("Mendeley 도구 사용: \(name)", "Use Mendeley tool: \(name)"), details: [String(detail.prefix(4000))])
            let answer = Self.approve(request)
            guard Self.allowed(answer) else {
                return ToolHub.failure(Self.notApproved(answer, refused: L("사용자가 \(name) 사용을 승인하지 않았어요.", "The user did not approve \(name).")))
            }
            guard available(name, context) != nil else { return ToolHub.failure(unavailable) }
        }
        if name == Self.checkName { return check(arguments, context) }
        if name == Self.referenceCheckName { return reference(arguments, context) }
        if name == "mendeley_bibtex", arguments["save"] as? Bool == true { return saveBibTeX(arguments, context) }
        return Mendeley.shared.call(name, arguments, account: context.asker)
    }

    // mendeley_bibtex with save (paper plan ⑨): the export as a file the paper's tools/bib_sync.py reads, never retyped by the AI.
    // The one paper project among the chat's writable folders gets sources/mendeley.bib (replaced each time, a snapshot of the
    // library); else the chat's own folder gets downloads/mendeley/<id>.bib. Never written through a link.
    private func saveBibTeX(_ arguments: [String: Any], _ context: ToolContext) -> [String: Any] {
        var plain = arguments; plain["save"] = nil
        let result = Mendeley.shared.call("mendeley_bibtex", plain, account: context.asker)
        guard result["isError"] as? Bool != true,
              let text = (result["content"] as? [[String: Any]])?.compactMap({ $0["text"] as? String }).joined(), text.contains("@") else { return result }
        let papers = context.roots.filter { $0.directory && $0.writable == true && PaperProject.isPaper($0.path) }
        let base: URL, rel: String
        if papers.count == 1 { base = URL(fileURLWithPath: papers[0].path); rel = "sources/mendeley.bib" }
        else if let chat = PaperFetch.chatFolder(room: context.room, roots: context.roots) {
            let id = ((arguments["folder_id"] ?? arguments["document_id"]) as? String ?? "library").filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
            base = chat; rel = "downloads/mendeley/" + (id.isEmpty ? "library" : String(id.prefix(80))) + ".bib"
        } else { return ToolHub.failure(L("BibTeX를 저장할 논문 프로젝트나 채팅 폴더가 없어요. save 없이 불러 주세요.", "No paper project or chat folder to save the BibTeX in. Call it without save.")) }
        let fm = FileManager.default
        var path = base.path
        for part in rel.split(separator: "/") {
            path += "/" + part
            if (try? fm.destinationOfSymbolicLink(atPath: path)) != nil {
                return ToolHub.failure(L("\(rel) 경로에 링크가 있어서 저장하지 않았어요.", "Not saved: \(rel) goes through a link."))
            }
        }
        let target = base.appendingPathComponent(rel)
        do {
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: target, atomically: true, encoding: .utf8)
        } catch { return ToolHub.failure(error.localizedDescription) }
        let count = text.split(separator: "\n").filter { $0.hasPrefix("@") }.count
        let sync = papers.count == 1 ? "python3 tools/bib_sync.py --write (command bib-sync)" : "python3 tools/bib_sync.py \(target.path) --write"
        return ["content": [["type": "text", "text": "Saved \(count) BibTeX entries to \(target.path). In the paper project, run \(sync) to update manuscript/refs.bib (keys kept, nothing removed)."]], "isError": false]
    }

    // A write handler supplies one readable preview per target, all on the same card.
    static func approvalRequest(_ name: String, kind: Mendeley.ToolKind, context: ToolContext, title: String,
                                details: [String], allowLabel: String? = nil) -> ProjectApproval {
        let irreversible = kind == .irreversible
        let warning = irreversible ? [L("되돌릴 수 없어요.", "This cannot be undone.")] : []
        let alwaysAllow: (() -> Void)? = irreversible ? nil : { Mendeley.shared.setRule(name, .allow) }
        var request = ProjectApproval(room: context.room, run: context.projectRun ?? UUID(), title: title,
                                      detail: (warning + details).joined(separator: "\n\n"), alwaysAllow: alwaysAllow)
        request.allowLabel = allowLabel
        return request
    }

    // The chat's attached PDFs: single-file roots of this answer's session (Attach file, drag and drop, paste).
    static func attachments(_ roots: [WorkspaceRoot]) -> [URL] {
        roots.filter { !$0.directory && $0.path.lowercased().hasSuffix(".pdf") }.map { URL(fileURLWithPath: $0.path) }
    }

    private func check(_ arguments: [String: Any], _ context: ToolContext) -> [String: Any] {
        let files = Self.attachments(context.roots)
        guard !files.isEmpty else {
            return ToolHub.failure(L("이 채팅에 첨부된 PDF가 없어요. 채팅의 파일 첨부로 PDF를 먼저 넣어 주세요.", "No PDF is attached to this chat. Attach the PDF to the chat first."))
        }
        let named = (arguments["attachment"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fits = named.isEmpty ? files : files.filter { $0.path == named || $0.lastPathComponent == named }
        guard fits.count == 1, let file = fits.first else {
            return ToolHub.failure((named.isEmpty ? L("첨부된 PDF가 여러 개예요. 하나를 골라 주세요: ", "Several PDFs are attached; name one: ")
                                                  : L("첨부된 PDF 중에 그 이름이 하나로 정해지지 않아요: ", "No single attached PDF has that name: "))
                                   + files.map(\.lastPathComponent).joined(separator: ", "))
        }
        func string(_ key: String) -> String? {
            (arguments[key] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        let authors = (arguments["authors"] as? [String] ?? (arguments["authors"] as? String).map { $0.components(separatedBy: ";") } ?? [])
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let paper = MendeleyPDF.Paper(title: string("title"), authors: authors, year: (arguments["year"] as? NSNumber)?.intValue, doi: string("doi"))
        let ask = MendeleyAsk(choice: (arguments["choice"] as? NSNumber)?.intValue, paper: paper, source: string("source"), folder: string("folder"),
                              scope: "\(context.room)|\(context.asker?.id ?? "")")
        let plan = Mendeley.shared.plan(file, ask)
        var text = plan.preview
        switch plan.stage {
        case .ready:
            if Mendeley.savesPDFs() {
                let id = String(UUID().uuidString.prefix(8)).lowercased()
                lock.withLock {
                    pending = pending.filter { $0.value.busy || Date().timeIntervalSince($0.value.made) < 86400 }
                    pending[id] = Pending(plan: plan, room: context.room, asker: context.asker?.id, made: Date())
                }
                text += "\nsave_id: \(id) (call mendeley_save_pdf with it only if the user asked to save)"
            } else {
                text += "\n" + L("PDF 저장이 꺼져 있어서 저장하지 않아요. 설정 → MCP → mendeley ⋯ → 도구…에서 mendeley_save_pdf를 '승인 필요'나 '항상 허용'으로 바꾸면 저장할 수 있어요.",
                                 "Saving PDFs is switched off, so nothing is saved. Set mendeley_save_pdf to Ask or Always allow in Settings → MCP → mendeley ⋯ → Tools… to save.")
            }
        case .choose: text += "\n(Show these choices to the user and call again with their number as `choice`; never pick for them.)"
        case .type: text += "\n(Ask the user; call again with what they confirm. Never fill it in yourself.)"
        case .stored, .stopped: break
        }
        return ["content": [["type": "text", "text": text]], "isError": { if case .stopped = plan.stage { return true }; return false }()]
    }

    // Folder, document and annotation tools: read what would change (the plan), one card with it (Ask), then only those writes, each after
    // this chat's access is checked again (`apply` hands that check to the module as `still`).
    private func planned(_ name: String, _ context: ToolContext, tool: Mendeley.Tool, ready: Bool, title: String, preview: String,
                         apply: (@escaping () -> String?) -> [String: Any]) -> [String: Any] {
        guard ready else { return apply { nil } }
        let needsApproval = Mendeley.rule(name) == .ask
        if needsApproval {
            let request = Self.approvalRequest(name, kind: tool.kind, context: context, title: title, details: [preview])
            let answer = Self.approve(request)
            guard Self.allowed(answer) else {
                return ["content": [["type": "text", "text": Self.notApproved(answer, refused: L("사용자가 승인하지 않았어요. 아무것도 바꾸지 않았어요.", "The user did not approve. Nothing was changed."))]]]
            }
        }
        return apply { [self] in
            guard available(name, context) != nil else { return L("이 채팅에서 \(name)을 더 쓸 수 없어요.", "\(name) is no longer available in this chat.") }
            return Mendeley.rule(name) == .ask && !needsApproval ? L("이 작업에 승인이 필요해졌어요.", "This now requires approval.") : nil
        }
    }

    private func save(_ arguments: [String: Any], _ context: ToolContext, tool: Mendeley.Tool) -> [String: Any] {
        let id = (arguments["save_id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let again = L(" mendeley_pdf_check로 다시 확인해 주세요.", " Check it again with mendeley_pdf_check.")
        var running = false
        // Taken under the lock before any card: one call per id at a time.
        let claimed = lock.withLock { () -> Pending? in
            guard var entry = pending[id], entry.room == context.room, entry.asker == context.asker?.id, entry.plan.save != nil else { return nil }
            guard !entry.busy else { running = true; return nil }
            entry.busy = true; pending[id] = entry
            return entry
        }
        guard let entry = claimed, let save = entry.plan.save else {
            return ToolHub.failure(running ? L("이 저장은 이미 진행 중이에요. 끝날 때까지 기다려 주세요.", "This save is already under way; wait for it to finish.")
                                           : L("이 채팅에서 확인한 저장이 아니에요.", "That is not a save checked in this chat.") + again)
        }
        func drop() { lock.withLock { _ = pending.removeValue(forKey: id) } }
        // Still the attached file, this chat's access, the settings and login it was checked with, and the same bytes: else a new check and a new card.
        func access() -> String? {
            guard Self.attachments(context.roots).contains(where: { $0.path == entry.plan.file.path }),
                  available(tool.name, context) != nil else {
                return L("이 채팅의 첨부나 권한이 바뀌었어요.", "This chat's attachment or access changed.")
            }
            return nil
        }
        func changed() -> String? { access() ?? Mendeley.shared.current(entry.plan) }
        if let why = changed() { drop(); return ToolHub.failure(why + again) }
        let needsApproval = Mendeley.rule(tool.name) == .ask
        if needsApproval {
            let title = entry.tries == 0 ? L("Mendeley에 PDF 저장", "Save the PDF to Mendeley") : L("Mendeley 저장 다시 시도", "Try the Mendeley save again")
            let request = Self.approvalRequest(tool.name, kind: tool.kind, context: context, title: title,
                                               details: [entry.plan.preview], allowLabel: L("저장", "Save"))
            let answer = Self.approve(request)
            guard Self.allowed(answer) else {
                drop()
                return ["content": [["type": "text", "text": Self.notApproved(answer, refused: L("사용자가 저장을 취소했어요. 아무것도 쓰지 않았어요.", "The user cancelled the save. Nothing was written."))]]]
            }
        }
        // The card may have been open a while: everything is looked at again right before the first write.
        if let why = changed() { drop(); return ToolHub.failure(why + again) }
        // And again right before each write (register asks): a chat locked or saving switched off meanwhile stops what is left.
        let saved = Mendeley.shared.register(save) {
            if let why = access() { return why }
            return Mendeley.rule(tool.name) == .ask && !needsApproval
                ? L("이 저장에 승인이 필요해졌어요.", "This save now requires approval.") : nil
        }
        lock.withLock {
            if saved.problem == nil, !saved.retry.isEmpty { pending[id]?.tries += 1; pending[id]?.busy = false } else { pending.removeValue(forKey: id) }
        }
        var text = Mendeley.report(saved)
        if saved.problem == nil, !saved.retry.isEmpty { text += "\n(To retry, call mendeley_save_pdf with save_id \(id) again when the user asks.)" }
        let finished = saved.problem == nil && saved.retry.isEmpty && !saved.steps.values.contains { if case .confirm = $0 { return true }; return false }
        return ["content": [["type": "text", "text": text]], "isError": !finished]
    }

    // MARK: A paper from a DOI, a link or a reference line, with its free PDF when there is one (tools 5/7, 7/7)

    /// Where a free PDF is fetched to: the chat's own folder, and only for an AI that may add the paper here.
    private func pdfFolder(_ context: ToolContext) -> URL? {
        available(Self.referenceAddName, context) == nil ? nil : PaperFetch.chatFolder(room: context.room, roots: context.roots)
    }

    /// A fetched PDF still in this chat's downloads/mendeley as a plain file (its bytes are read again by `current`). Each level
    /// is looked at itself, never through a link: a folder swapped for a symbolic link would lead out of the chat folder.
    private func fetchedPlace(_ file: URL, _ context: ToolContext) -> Bool {
        guard let folder = pdfFolder(context) else { return false }
        func kind(_ url: URL) -> FileAttributeType? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType }
        let downloads = folder.appendingPathComponent("downloads", isDirectory: true), dir = downloads.appendingPathComponent("mendeley", isDirectory: true)
        return kind(downloads) == .typeDirectory && kind(dir) == .typeDirectory && kind(file) == .typeRegular
            && file.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path
    }

    private func reference(_ arguments: [String: Any], _ context: ToolContext) -> [String: Any] {
        func string(_ key: String) -> String? {
            (arguments[key] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        guard let input = string("input") else {
            return ToolHub.failure(L("input에 DOI·링크·PMID나 참고문헌 한 줄을 넣어 주세요.", "Give a DOI, a link, a PMID or one reference line as input."))
        }
        let authors = (arguments["authors"] as? [String] ?? (arguments["authors"] as? String).map { $0.components(separatedBy: ";") } ?? [])
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let paper = MendeleyPDF.Paper(title: string("title"), authors: authors, year: (arguments["year"] as? NSNumber)?.intValue)
        let ask = MendeleyAsk(choice: (arguments["choice"] as? NSNumber)?.intValue, paper: paper, scope: "\(context.room)|\(context.asker?.id ?? "")")
        let plan = Mendeley.shared.referencePlan(input, ask, folder: pdfFolder(context))
        var text = plan.preview
        switch plan.stage {
        case .ready:
            if Mendeley.rule(Self.referenceAddName) != .block {
                // The same paper checked again in this chat by this AI keeps its id, so two checks never mean two cards for one item;
                // another pick from the same input's list is another save, so an earlier id never comes to mean it.
                let id = lock.withLock { () -> String in
                    references = references.filter { $0.value.busy || Date().timeIntervalSince($0.value.made) < 86400 }
                    let same = references.first { $0.value.room == context.room && $0.value.asker == context.asker?.id && $0.value.plan.key == plan.key
                        && $0.value.plan.save == plan.save && !$0.value.busy }
                    let id = same?.key ?? String(UUID().uuidString.prefix(8)).lowercased()
                    references[id] = ReferencePending(plan: plan, room: context.room, asker: context.asker?.id, made: Date())
                    return id
                }
                text += "\nsave_id: \(id) (call mendeley_reference_add with it only if the user asked to add the paper)"
            } else {
                text += "\n" + L("서지 등록이 꺼져 있어서 등록하지 않아요. 설정 → MCP → mendeley ⋯ → 도구…에서 mendeley_reference_add를 '승인 필요'나 '항상 허용'으로 바꾸면 등록할 수 있어요.",
                                 "Adding records is switched off, so nothing is added. Set mendeley_reference_add to Ask or Always allow in Settings → MCP → mendeley ⋯ → Tools… to add.")
            }
        case .choose: text += "\n(Show these choices to the user and call again with the same input and their number as `choice`; never pick for them.)"
        case .type: text += "\n(Ask the user; call again with the same input and what they confirm. Never fill it in yourself.)"
        case .stored, .stopped: break
        }
        return ["content": [["type": "text", "text": text]], "isError": { if case .stopped = plan.stage { return true }; return false }()]
    }

    private func referenceAdd(_ arguments: [String: Any], _ context: ToolContext, tool: Mendeley.Tool) -> [String: Any] {
        let id = (arguments["save_id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let again = L(" mendeley_reference_check로 다시 확인해 주세요.", " Check it again with mendeley_reference_check.")
        var running = false
        // Taken under the lock before any card: one call per id at a time.
        let claimed = lock.withLock { () -> ReferencePending? in
            guard var entry = references[id], entry.room == context.room, entry.asker == context.asker?.id, entry.plan.save != nil else { return nil }
            guard !entry.busy else { running = true; return nil }
            entry.busy = true; references[id] = entry
            return entry
        }
        guard let entry = claimed, let save = entry.plan.save else {
            return ToolHub.failure(running ? L("이 등록은 이미 진행 중이에요. 끝날 때까지 기다려 주세요.", "This is being added already; wait for it to finish.")
                                           : L("이 채팅에서 확인한 등록이 아니에요.", "That is not a paper checked in this chat.") + again)
        }
        func drop() { lock.withLock { _ = references.removeValue(forKey: id) } }
        func access() -> String? {
            if available(tool.name, context) == nil { return L("이 채팅의 권한이 바뀌었어요.", "This chat's access changed.") }
            if let file = entry.plan.file, !fetchedPlace(file, context) {
                return L("받은 PDF가 이 채팅 폴더의 downloads/mendeley에 없어요.", "The fetched PDF is no longer in this chat folder's downloads/mendeley.")
            }
            return nil
        }
        func changed() -> String? { access() ?? Mendeley.shared.current(entry.plan) }
        if let why = changed() { drop(); return ToolHub.failure(why + again) }
        let needsApproval = Mendeley.rule(tool.name) == .ask
        if needsApproval {
            let title = entry.tries == 0 ? L("Mendeley에 서지 등록", "Add the record to Mendeley") : L("Mendeley 서지 등록 다시 시도", "Try adding the record again")
            let request = Self.approvalRequest(tool.name, kind: tool.kind, context: context, title: title, details: [entry.plan.preview], allowLabel: L("등록", "Add"))
            let answer = Self.approve(request)
            guard Self.allowed(answer) else {
                drop()
                return ["content": [["type": "text", "text": Self.notApproved(answer, refused: L("사용자가 등록을 취소했어요. 아무것도 쓰지 않았어요.", "The user cancelled. Nothing was written."))]]]
            }
        }
        if let why = changed() { drop(); return ToolHub.failure(why + again) }
        let saved = Mendeley.shared.register(save) {
            if let why = changed() { return why + again }
            return Mendeley.rule(tool.name) == .ask && !needsApproval ? L("이 등록에 승인이 필요해졌어요.", "Adding it now requires approval.") : nil
        }
        lock.withLock {
            if saved.problem == nil, !saved.retry.isEmpty { references[id]?.tries += 1; references[id]?.busy = false } else { references.removeValue(forKey: id) }
        }
        var text = Mendeley.report(saved)
        // What this call sent, not what Mendeley may fill in on its side afterwards.
        if case .done? = saved.steps[.document] {
            text += "\n" + L("보낸 서지 (Mendeley가 등록 뒤 서버에서 보강할 수 있어요):", "Record sent (Mendeley may fill in more on its side):") + "\n" + entry.plan.sent.joined(separator: "\n")
        }
        if let document = saved.document {
            text += "\n" + L("폴더에 넣으려면 mendeley_folder_add(folder: …, document_ids: [\"\(document)\"])를 쓰세요.",
                             "To put it in a folder, use mendeley_folder_add(folder: …, document_ids: [\"\(document)\"]).")
        }
        if saved.problem == nil, !saved.retry.isEmpty { text += "\n(To retry, call mendeley_reference_add with save_id \(id) again when the user asks.)" }
        let finished = saved.problem == nil && saved.retry.isEmpty && !saved.steps.values.contains { if case .confirm = $0 { return true }; return false }
        return ["content": [["type": "text", "text": text]], "isError": !finished]
    }
}
