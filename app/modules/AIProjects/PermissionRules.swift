import Foundation
import Combine
import AIAccounts
import AILocalization
import AIWorkspace

// Rules the user allowed on Claude's own permission cards with "For this chat" or "Always in this project"
// (AskLink.native), given to the next Claude calls as permissions.allow (WorkspaceInvocation.allowRules): Claude's deny
// rules (knowledge, Git data) still win over them. For a chat they live in memory until the app quits; for a project in
// project-permissions.json, by the project's id (its folder for one linked before ids). The rules are Claude's own
// suggestions as it wrote them, never widened.
public final class PermissionRules: ObservableObject {
    public struct Entry {
        public let rule: String
        public let savedAt: Date?
        public let card: String?
    }

    public static let shared = PermissionRules(url: URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("project-permissions.json"))
    public let objectWillChange = ObservableObjectPublisher()
    let url: URL
    private let lock = NSLock()
    private var chats: [UUID: [String]] = [:]
    init(url: URL) { self.url = url }

    struct Approval: Codable {
        var savedAt: Date
        var card: String?
    }
    struct Saved: Codable {
        var version = 1
        var projects: [String: [String]] = [:]
        var approvals: [String: [String: Approval]]?
    }
    static func key(_ project: ProjectBinding) -> String { project.id ?? project.root }

    private static func projectKeys(_ bindings: [ProjectBinding]) -> [String] {
        var seen = Set<String>()
        return bindings.flatMap { binding -> [String] in
            // Legacy bindings can use either the Git common path or their worktree root.
            if (binding.id == nil || binding.id == binding.common), !binding.common.isEmpty, binding.common != binding.root {
                return [binding.common, binding.root]
            }
            return [Self.key(binding)]
        }.filter { seen.insert($0).inserted }
    }

    public func entries(room: UUID) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return chats[room] ?? []
    }

    // The project screen can include multiple legacy worktree keys. The same text is shown once.
    public func entries(project bindings: [ProjectBinding]) throws -> [Entry] {
        lock.lock(); defer { lock.unlock() }
        let saved = try load()
        var entries: [Entry] = []
        var seen = Set<String>()
        let keys = Self.projectKeys(bindings)
        for key in keys {
            for rule in saved.projects[key] ?? [] where seen.insert(rule).inserted {
                let info = keys.compactMap { saved.approvals?[$0]?[rule] }.max { $0.savedAt < $1.savedAt }
                entries.append(Entry(rule: rule, savedAt: info?.savedAt, card: info?.card))
            }
        }
        return entries
    }

    public func revoke(_ rule: String, room: UUID) {
        lock.lock(); defer { lock.unlock() }
        guard let old = chats[room], old.contains(rule) else { return }
        let remaining = old.filter { $0 != rule }
        chats[room] = remaining.isEmpty ? nil : remaining
        changed()
    }

    // nil clears the project's rules. The file is replaced only after the entire change is ready.
    public func revoke(_ rule: String?, project bindings: [ProjectBinding]) throws {
        lock.lock(); defer { lock.unlock() }
        var saved = try load()
        var removed = false
        for key in Self.projectKeys(bindings) {
            guard let old = saved.projects[key] else { continue }
            let remaining = rule.map { value in old.filter { $0 != value } } ?? []
            guard remaining != old else { continue }
            saved.projects[key] = remaining.isEmpty ? nil : remaining
            if let rule, !remaining.isEmpty { saved.approvals?[key]?[rule] = nil }
            else { saved.approvals?[key] = nil }
            removed = true
        }
        if removed { try save(saved); changed() }
    }

    // What a call in this chat may do without asking: the chat's rules, then its project's. None while Settings by AI
    // turns this AI's outside sandbox or terminal off: a remembered rule would let Claude skip the card that refuses it.
    public func rules(room: UUID, project: ProjectBinding?, asker: Account?) -> [String] {
        guard AskLink.outsideAllowed(asker) else { return [] }
        lock.lock(); defer { lock.unlock() }
        let chatRules = chats[room] ?? []
        guard let project, let saved = try? load() else { return chatRules }
        var seen = Set(chatRules)
        let projectRules = Self.projectKeys([project]).flatMap { saved.projects[$0] ?? [] }
        return chatRules + projectRules.filter { seen.insert($0).inserted }
    }

    // false: not saved (no project, or a file this version cannot read, which is never overwritten).
    @discardableResult func remember(_ new: [String], _ scope: ApprovalScope, room: UUID, project: ProjectBinding?, card: String?) -> Bool {
        func additions(to old: [String]) -> [String] {
            var seen = Set(old)
            return new.filter { seen.insert($0).inserted }
        }
        lock.lock(); defer { lock.unlock() }
        switch scope {
        case .chat:
            let old = chats[room] ?? [], added = additions(to: old)
            guard !added.isEmpty else { return true }
            chats[room] = old + added
        case .project:
            guard let project, var saved = try? load() else { return false }
            let key = Self.key(project)
            let old = saved.projects[key] ?? [], added = additions(to: old)
            guard !added.isEmpty else { return true }
            saved.projects[key] = old + added
            let approval = Approval(savedAt: Date(), card: card)
            var approvals = saved.approvals ?? [:]
            for rule in added { approvals[key, default: [:]][rule] = approval }
            saved.approvals = approvals
            do { try save(saved) } catch { return false }
        }
        changed()
        return true
    }

    // false: the project file is there but cannot be read, so "Always in this project" is not offered.
    var canSave: Bool { lock.lock(); defer { lock.unlock() }; return (try? load()) != nil }

    private func load() throws -> Saved {
        do {
            let data = try Data(contentsOf: url)
            let saved = try JSONDecoder().decode(Saved.self, from: data)
            if saved.version <= 1 { return saved }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Saved()
        } catch {}
        throw NSError(domain: "PermissionRules", code: 1, userInfo: [NSLocalizedDescriptionKey:
            L("저장된 허용 규칙을 읽을 수 없어요.", "Could not read the saved permission rules.")])
    }

    private func save(_ saved: Saved) throws {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: url, options: .atomic)
        } catch {
            throw NSError(domain: "PermissionRules", code: 2, userInfo: [NSLocalizedDescriptionKey:
                L("허용 규칙 파일을 변경할 수 없어요.", "Could not change the permission rules file.")])
        }
    }

    private func changed() {
        DispatchQueue.main.async { self.objectWillChange.send() }
    }
}
