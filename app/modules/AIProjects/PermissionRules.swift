import Foundation
import AIAccounts
import AIWorkspace

// Rules the user allowed on Claude's own permission cards with "For this chat" or "Always in this project"
// (AskLink.native), given to the next Claude calls as permissions.allow (WorkspaceInvocation.allowRules): Claude's deny
// rules (knowledge, Git data) still win over them. For a chat they live in memory until the app quits; for a project in
// project-permissions.json, by the project's id (its folder for one linked before ids). The rules are Claude's own
// suggestions as it wrote them, never widened.
public final class PermissionRules {
    public static let shared = PermissionRules(url: URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("project-permissions.json"))
    let url: URL
    private let lock = NSLock()
    private var chats: [UUID: [String]] = [:]
    init(url: URL) { self.url = url }

    struct Saved: Codable { var version = 1; var projects: [String: [String]] = [:] }
    static func key(_ project: ProjectBinding) -> String { project.id ?? project.root }

    // What a call in this chat may do without asking: the chat's rules, then its project's. None while Settings by AI
    // turns this AI's outside sandbox or terminal off: a remembered rule would let Claude skip the card that refuses it.
    public func rules(room: UUID, project: ProjectBinding?, asker: Account?) -> [String] {
        guard AskLink.outsideAllowed(asker) else { return [] }
        lock.lock(); defer { lock.unlock() }
        let saved = project.flatMap { load()?.projects[Self.key($0)] } ?? []
        return (chats[room] ?? []) + saved.filter { !(chats[room] ?? []).contains($0) }
    }

    // false: not saved (no project, or a file this version cannot read, which is never overwritten).
    @discardableResult func remember(_ new: [String], _ scope: ApprovalScope, room: UUID, project: ProjectBinding?) -> Bool {
        func merged(_ old: [String]) -> [String] { old + new.filter { !old.contains($0) } }
        lock.lock(); defer { lock.unlock() }
        switch scope {
        case .chat:
            chats[room] = merged(chats[room] ?? [])
            return true
        case .project:
            guard let project, var saved = load() else { return false }
            saved.projects[Self.key(project)] = merged(saved.projects[Self.key(project)] ?? [])
            guard let data = try? JSONEncoder().encode(saved) else { return false }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            return (try? data.write(to: url, options: .atomic)) != nil
        }
    }

    // false: the project file is there but cannot be read, so "Always in this project" is not offered.
    var canSave: Bool { lock.lock(); defer { lock.unlock() }; return load() != nil }

    // nil: there is a file but it cannot be read.
    private func load() -> Saved? {
        guard FileManager.default.fileExists(atPath: url.path) else { return Saved() }
        guard let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.version <= 1 else { return nil }
        return saved
    }
}
