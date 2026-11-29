import Foundation
import AIWorkspace
import AIIntegrations

// Mendeley (AIIntegrations) offered as tools: only to the AIs that use it. Every one only reads, so Enterprise chats get
// them too, with the note that their arguments leave this Mac (the outside servers' rule, ExternalMCPTools.swift).
final class MendeleyTools: ToolProvider {
    static let shared = MendeleyTools()
    var active: Bool { Mendeley.shared.active }
    func tools() -> [[String: Any]] { Mendeley.shared.tools(for: nil) }
    func tools(context: ToolContext) -> [[String: Any]] {
        let list = Mendeley.shared.tools(for: context.asker)
        guard !list.isEmpty, ExternalMCP.isEnterprise(context.room) else { return list }
        return list.map { tool in
            var copy = tool
            copy["description"] = ExternalMCP.enterpriseNote + (tool["description"] as? String ?? "")
            return copy
        }
    }
    func call(_ name: String, _ arguments: [String: Any], context: ToolContext) -> [String: Any] {
        Mendeley.shared.call(name, arguments, account: context.asker)
    }
}
