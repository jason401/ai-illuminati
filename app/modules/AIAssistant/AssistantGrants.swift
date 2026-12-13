import Foundation
import AILocalization

// What the user let the assistant use beyond its table, from an access card (assistant_request_access): one call, or
// until the end of today. "Always" is not kept here: it changes the table itself (every chat), through the App.
// grants.json; the user cancels one in Settings → MCP or on the iPhone.
public struct AssistantGrant: Codable, Identifiable, Equatable {
    public enum Scope: String, Codable, CaseIterable { case once, today, always }
    public var id: String
    public var tool: String
    public var scope: Scope
    public var created: Date
    public var until: Date
    public var plan: UUID?
}

extension AssistantStore {
    public var grants: [AssistantGrant] { lock.lock(); defer { lock.unlock() }; return read("grants.json", [AssistantGrant].self) ?? [] }
    public func liveGrants(now: Date) -> [AssistantGrant] { grants.filter { $0.until > now } }

    @discardableResult func addGrant(tool: String, scope: AssistantGrant.Scope, plan: UUID?, now: Date) -> AssistantGrant? {
        guard scope != .always else { return nil }
        let until = scope == .once ? now.addingTimeInterval(86_400) : Calendar.current.startOfDay(for: now).addingTimeInterval(86_400)
        let grant = AssistantGrant(id: "g" + UUID().uuidString.prefix(8).lowercased(), tool: tool, scope: scope, created: now, until: until, plan: plan)
        lock.lock(); defer { lock.unlock() }
        let list = (read("grants.json", [AssistantGrant].self) ?? []).filter { $0.until > now }
        return write("grants.json", list + [grant]) ? grant : nil
    }
    func hasGrant(_ tool: String, now: Date) -> Bool { liveGrants(now: now).contains { $0.tool == tool } }
    /// A call the grant allows, taken in one step: today's grant stays, a one-call grant is used up (the oldest first) and
    /// saved as used before the call runs. False: no grant left (another call took it) or it could not be saved.
    func useGrant(_ tool: String, now: Date) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var list = (read("grants.json", [AssistantGrant].self) ?? []).filter { $0.until > now }
        if list.contains(where: { $0.tool == tool && $0.scope == .today }) { return true }
        guard let index = list.firstIndex(where: { $0.tool == tool && $0.scope == .once }) else { return false }
        list.remove(at: index)
        return write("grants.json", list)
    }
    /// Once (2026-12): a grant for a tool the app offered as its own before follows it to its server ("<server>__<tool>").
    public func moveGrants(_ tools: Set<String>, to server: String) {
        lock.lock(); defer { lock.unlock() }
        var list = read("grants.json", [AssistantGrant].self) ?? []
        guard list.contains(where: { tools.contains($0.tool) }) else { return }
        for i in list.indices where tools.contains(list[i].tool) { list[i].tool = server + "__" + list[i].tool }
        _ = write("grants.json", list)
    }
    @discardableResult func cancelGrant(_ id: String, now: Date) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let list = read("grants.json", [AssistantGrant].self) ?? []
        guard list.contains(where: { $0.id == id }) else { return false }
        return write("grants.json", list.filter { $0.id != id && $0.until > now })
    }
}

extension AssistantGrant.Scope {
    public var title: String {
        switch self {
        case .once: return L("이번 1번", "This once")
        case .today: return L("오늘만", "Today only")
        case .always: return L("항상 (모든 방)", "Always (every chat)")
        }
    }
}
