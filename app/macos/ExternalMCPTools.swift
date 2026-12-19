import Foundation
import Combine
import AILocalization
import AIWorkspace
import AIRuntime
import AIProjects
import AIChat
import AIIntegrations

// Outside MCP servers' tools as ToolHub offers them (the connections live in AIIntegrations): only the servers the
// answering AI uses, only read tools in Enterprise chats, and a tool set to "ask" waits for the chat's approval card.
extension ExternalMCP: @retroactive ToolProvider {
    // Enterprise chats get read tools only: bringing data in is fine, but a tool that writes would carry the chat's data
    // out to a server the organization did not pick. A read tool's arguments still leave, so the model is told to keep them short.
    static var isEnterprise: (UUID) -> Bool = { room in
        let look = { ChatLink.shared.conversations().first { $0.id == room }?.isEnterprise ?? false }
        return Thread.isMainThread ? look() : DispatchQueue.main.sync(execute: look)
    }
    static let enterpriseNote = "[Organization-locked chat: read tool only. Its arguments leave this Mac: send search words or ids, never the chat's unpublished content.] "

    public func tools(context: ToolContext) -> [[String: Any]] {
        let list = tools(for: context.asker)
        guard !list.isEmpty, Self.isEnterprise(context.room) else { return list }
        return tools(for: context.asker, readOnly: true).map { tool in
            var copy = tool
            copy["description"] = Self.enterpriseNote + (tool["description"] as? String ?? "")
            return copy
        }
    }

    // A file returned as base64 (Drive downloads and exports) is kept in the chat folder and named instead (MCPFiles).
    public func call(_ name: String, _ arguments: [String: Any], context: ToolContext) -> [String: Any] {
        let result = call(name, arguments, account: context.asker, readOnly: Self.isEnterprise(context.room)) { Self.approve($0, $1, arguments, context) }
        return MCPFiles.keep(result, in: PaperFetch.chatFolder(room: context.room, roots: context.roots))
    }

    /// The chat's approval card; "Always allow" there saves the rule. Tests replace it.
    static var approve: (String, String, [String: Any], ToolContext) -> ExternalMCP.Approval = { server, tool, arguments, context in
        let detail = (try? JSONSerialization.data(withJSONObject: arguments, options: [.prettyPrinted, .sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
        var request = ProjectApproval(room: context.room, run: context.projectRun ?? UUID(),
                                      title: L("\(server) 도구 사용: \(tool)", "Use \(server) tool: \(tool)"), detail: String(detail.prefix(4000)))
        request.alwaysAllow = { ExternalMCP.shared.setRule(server, tool, .allow) }
        return ToolHub.approval(ProjectCenter.shared.decision(request, token: DebateCancellation(), deadline: Date().addingTimeInterval(ExternalMCP.approvalWait)))
    }
}

// Outside servers that stopped for a sign-in (or a key) wait in the inbox until they connect again (InboxOutside), and a
// server another app put into mcp.json waits there until the user turns it on or takes it out.
enum ExternalMCPInbox {
    private static var watch: AnyCancellable?
    static func start() {
        InboxOutside.shared.signIn = { ExternalMCP.shared.signIn($0) }
        InboxOutside.shared.dismissNote = { ExternalMCP.shared.quietWaiting($0) }
        watch = ExternalMCP.shared.$status.receive(on: DispatchQueue.main).sink { status in
            let before = Dictionary(InboxOutside.shared.logins.map { (($0.note == nil ? "" : "note:") + $0.server, $0) }) { a, _ in a }
            let logins = status.filter { $0.value.state == .needsLogin && !$0.value.signingIn }.keys.sorted().map { name in
                before[name].map { InboxLogin(server: name, oauth: status[name]?.oauth ?? $0.oauth, at: $0.at) }
                    ?? InboxLogin(server: name, oauth: status[name]?.oauth ?? false, at: Date())
            } + status.filter { $0.value.inbox }.keys.sorted().map { name in
                let note = L("다른 앱이 추가한 서버예요. 설정 › MCP에서 실행할 명령을 보고 켜 주세요.",
                             "Another app added this server. Check its command in Settings › MCP, then turn it on.")
                return InboxLogin(server: name, oauth: false, at: before["note:" + name]?.at ?? Date(), note: note)
            }
            if logins != InboxOutside.shared.logins { InboxOutside.shared.logins = logins }
        }
    }
}
