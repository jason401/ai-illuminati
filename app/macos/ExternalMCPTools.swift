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
    static var approve: (String, String, [String: Any], ToolContext) -> Bool = { server, tool, arguments, context in
        let detail = (try? JSONSerialization.data(withJSONObject: arguments, options: [.prettyPrinted, .sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
        var request = ProjectApproval(room: context.room, run: context.projectRun ?? UUID(),
                                      title: L("\(server) 도구 사용: \(tool)", "Use \(server) tool: \(tool)"), detail: String(detail.prefix(4000)))
        request.alwaysAllow = { ExternalMCP.shared.setRule(server, tool, .allow) }
        return ProjectCenter.shared.approve(request, token: DebateCancellation(), deadline: Date().addingTimeInterval(ExternalMCP.approvalWait))
    }
}

// Outside servers that stopped for a sign-in (or a key) wait in the inbox until they connect again (InboxOutside), and a
// server to add again (ExternalMCP.addAgain) until it is added or taken out.
enum ExternalMCPInbox {
    private static var watch: AnyCancellable?
    static func start() {
        InboxOutside.shared.signIn = { ExternalMCP.shared.signIn($0) }
        InboxOutside.shared.dismissNote = { ExternalMCP.shared.dismissAddAgain($0) }
        watch = ExternalMCP.shared.$status.receive(on: DispatchQueue.main).sink { status in
            let before = Dictionary(InboxOutside.shared.logins.map { (($0.note == nil ? "" : "note:") + $0.server, $0) }) { a, _ in a }
            let logins = status.filter { $0.value.state == .needsLogin && !$0.value.signingIn }.keys.sorted().map { name in
                before[name].map { InboxLogin(server: name, oauth: status[name]?.oauth ?? $0.oauth, at: $0.at) }
                    ?? InboxLogin(server: name, oauth: status[name]?.oauth ?? false, at: Date())
            } + ExternalMCP.addAgain.map { name in
                let note = L("이 앱에 다시 추가해 주세요: AI Face › 설정 › AI › 다른 앱 연결…로 복사해서 설정 › MCP › 서버 추가…에 붙여 넣어요.",
                             "Add it to this app again: copy it with AI Face › Settings › AI › Connect another app…, then paste it into Settings › MCP › Add Server….")
                return InboxLogin(server: name, oauth: false, at: before["note:" + name]?.at ?? Date(), note: note)
            }
            if logins != InboxOutside.shared.logins { InboxOutside.shared.logins = logins }
        }
    }
}
