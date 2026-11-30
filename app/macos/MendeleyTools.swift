import Foundation
import AILocalization
import AIWorkspace
import AIRuntime
import AIProjects
import AIIntegrations

// Mendeley (AIIntegrations) offered as tools: only to the AIs that use it. The library tools only read, so Enterprise chats
// get them too, with the note that their arguments leave this Mac (the outside servers' rule, ExternalMCPTools.swift).
// Saving a chat's PDF (MendeleySavePlan.swift): `mendeley_pdf_check` reads and previews, `mendeley_save_pdf` writes.
// Neither is offered in an Enterprise chat or to a consulted AI. Each tool follows its rule in Settings → MCP → Tools…:
// blocked tools are not offered, Ask shows a card on each call; the save is blocked until the user picks Ask (one card
// per request) or Always allow (no card). Only a PDF the user attached to this chat (its root in the answer's tool session), and only
// the bytes the check saw: the AI names an attachment and a save id, never a path.
final class MendeleyTools: ToolProvider {
    static let shared = MendeleyTools()
    static let checkName = Mendeley.checkTool, saveName = Mendeley.saveTool
    static var saveNames: [String] { [checkName, saveName] }
    /// The chat's approval card (tests replace it); unanswered for `approvalWait` is no.
    static var approve: (ProjectApproval) -> Bool = { request in
        ProjectCenter.shared.approve(request, token: DebateCancellation(), deadline: Date().addingTimeInterval(approvalWait))
    }
    static var approvalWait: TimeInterval = 300

    // busy: a call holds it (card open or writing); a second call with the same id is turned away, not shown a second card.
    private struct Pending { let plan: MendeleyPlan; let room: UUID; let asker: String?; let made: Date; var tries = 0, busy = false }
    private let lock = NSLock()
    private var pending: [String: Pending] = [:]

    var active: Bool { Mendeley.shared.active }
    func tools() -> [[String: Any]] { Mendeley.shared.tools(for: nil) }
    func tools(context: ToolContext) -> [[String: Any]] {
        let list = Mendeley.shared.tools(for: context.asker)
        guard !list.isEmpty else { return list }
        guard ExternalMCP.isEnterprise(context.room) else { return list + saveTools(context) }
        return list.map { tool in
            var copy = tool
            copy["description"] = ExternalMCP.enterpriseNote + (tool["description"] as? String ?? "")
            return copy
        }
    }

    func call(_ name: String, _ arguments: [String: Any], context: ToolContext) -> [String: Any] {
        guard Self.saveNames.contains(name) else {
            guard Mendeley.rule(name) != .ask || ask(name, arguments, context) else { return declined(name) }
            return Mendeley.shared.call(name, arguments, account: context.asker)
        }
        // The list's rules again at the call: nothing is read or written for a chat that may not save.
        guard saveTools(context).contains(where: { $0["name"] as? String == name }) else {
            return ToolHub.failure(L("이 채팅에서는 Mendeley PDF 저장을 쓸 수 없어요.", "Saving PDFs to Mendeley is not available in this chat."))
        }
        if name == Self.saveName { return save(arguments, context) }
        guard Mendeley.rule(name) != .ask || ask(name, arguments, context) else { return declined(name) }
        return check(arguments, context)
    }

    // A tool set to Ask: the chat's card with its inputs; "Always allow" there saves the rule (the save has its own card).
    private func ask(_ name: String, _ arguments: [String: Any], _ context: ToolContext) -> Bool {
        let detail = (try? JSONSerialization.data(withJSONObject: arguments, options: [.prettyPrinted, .sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let request = ProjectApproval(room: context.room, run: context.projectRun ?? UUID(),
                                      title: L("\(Mendeley.name) 도구 사용: \(name)", "Use \(Mendeley.name) tool: \(name)"), detail: String(detail.prefix(4000)),
                                      alwaysAllow: { Mendeley.shared.setRule(name, .allow) })
        return Self.approve(request)
    }
    private func declined(_ name: String) -> [String: Any] {
        ["content": [["type": "text", "text": L("사용자가 \(name) 사용을 승인하지 않았어요.", "The user did not approve \(name).")]], "isError": true]
    }

    private func saveTools(_ context: ToolContext) -> [[String: Any]] {
        guard context.origin == .member, Mendeley.shared.active, context.asker.map(Mendeley.usedBy) ?? true, !ExternalMCP.isEnterprise(context.room),
              Mendeley.rule(Self.checkName) != .block else { return [] }
        let text = { (about: String) -> [String: Any] in ["type": "string", "description": about] }
        let attachment = text("The attached PDF's file name as the chat shows it (leave out when only one PDF is attached)")
        var list: [[String: Any]] = [[
            "name": Self.checkName,
            "description": "[Mendeley, reads only] Check a PDF the user attached to this chat against their Mendeley library before saving it: "
                + "which paper it is, whether it is saved already, the new or existing item, another PDF on it, the folder and what saving would do. "
                + "Show the user the preview as it is. When it offers numbered choices, ask the user and call again with `choice`; when the paper is "
                + "unknown, ask the user for the title, authors and year and call again with them. A ready preview gives a save_id.",
            "inputSchema": ["type": "object", "additionalProperties": false, "properties": [
                "attachment": attachment,
                "choice": ["type": "integer", "description": "The number the user picked from the last preview's list"],
                "title": text("The paper's title, as the user confirmed it"),
                "authors": ["type": "array", "items": ["type": "string"], "description": "Authors as the user confirmed them, \"Last, First\""],
                "year": ["type": "integer", "description": "Publication year, as the user confirmed it"],
                "doi": text("DOI, as the user confirmed it"), "source": text("Journal or proceedings, as the user confirmed it"),
                "folder": text("One of the user's existing Mendeley folders (name or id) the user asked for; no folder is made"),
            ] as [String: Any]] as [String: Any],
            "annotations": ["readOnlyHint": true]]]
        if Mendeley.savesPDFs() {
            list.append([
                "name": Self.saveName,
                "description": "[Mendeley, writes] Save a checked PDF: writes only what the preview showed (a new item or the existing one, the PDF, "
                    + (Mendeley.rule(Self.saveName) == .allow ? "the folder); the user allowed saving without a card. " : "the folder), after the user's approval card. ")
                    + "Use the save_id from mendeley_pdf_check only after the user asked to save. After a partial failure the same save_id tries "
                    + "again and skips what is done.",
                "inputSchema": ["type": "object", "additionalProperties": false, "required": ["save_id"],
                                "properties": ["save_id": text("save_id from mendeley_pdf_check")]] as [String: Any],
                "annotations": ["readOnlyHint": false, "destructiveHint": false]])
        }
        return list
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

    private func save(_ arguments: [String: Any], _ context: ToolContext) -> [String: Any] {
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
            guard Self.attachments(context.roots).contains(where: { $0.path == entry.plan.file.path }), !ExternalMCP.isEnterprise(context.room),
                  context.asker.map(Mendeley.usedBy) ?? true else {
                return L("이 채팅의 첨부나 권한이 바뀌었어요.", "This chat's attachment or access changed.")
            }
            return nil
        }
        func changed() -> String? { access() ?? Mendeley.shared.current(entry.plan) }
        if let why = changed() { drop(); return ToolHub.failure(why + again) }
        // Ask: the preview on one card, which can also switch the save to Always allow. Always allow: no card.
        var request = ProjectApproval(room: context.room, run: context.projectRun ?? UUID(),
                                      title: entry.tries == 0 ? L("Mendeley에 PDF 저장", "Save the PDF to Mendeley") : L("Mendeley 저장 다시 시도", "Try the Mendeley save again"),
                                      detail: entry.plan.preview, alwaysAllow: { Mendeley.shared.setRule(Self.saveName, .allow) })
        request.allowLabel = L("저장", "Save")
        guard Mendeley.rule(Self.saveName) == .allow || Self.approve(request) else {
            drop()
            return ["content": [["type": "text", "text": L("사용자가 저장을 취소했어요. 아무것도 쓰지 않았어요.", "The user cancelled the save. Nothing was written.")]]]
        }
        // The card may have been open a while: everything is looked at again right before the first write.
        if let why = changed() { drop(); return ToolHub.failure(why + again) }
        // And again right before each write (register asks): a chat locked or saving switched off meanwhile stops what is left.
        let saved = Mendeley.shared.register(save, still: access)
        lock.withLock {
            if saved.problem == nil, !saved.retry.isEmpty { pending[id]?.tries += 1; pending[id]?.busy = false } else { pending.removeValue(forKey: id) }
        }
        var text = Mendeley.report(saved)
        if saved.problem == nil, !saved.retry.isEmpty { text += "\n(To retry, call mendeley_save_pdf with save_id \(id) again when the user asks.)" }
        let finished = saved.problem == nil && saved.retry.isEmpty && !saved.steps.values.contains { if case .confirm = $0 { return true }; return false }
        return ["content": [["type": "text", "text": text]], "isError": !finished]
    }
}
