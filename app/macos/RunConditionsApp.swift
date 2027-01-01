import Foundation
import AIAccounts
import AIRuntime
@_spi(Coordinator) import AIWorkspace
import AIProjects
import AIIntegrations
import AIMacControl
import AIChat
import AISpaces

// What Answerer starts each tool with (RunConditions), put together by the app: Answerer knows nothing about
// folders, project work, outside servers or AutoGuard, and Workspace (Workspace.swift) gives only what this needs: the
// folder rules (`arguments`, `readRequests`, with the app's tool gateway), whether it is project work
// (`projectRunID`) and whether full access is on (`fullAccessActive`).
extension RunConditions {
    static func app(_ account: Account, _ workspace: WorkspaceInvocation? = nil, screen: Bool = false, answer: ChatApp.ScreenAnswer? = nil) -> RunConditions {
        var run = RunConditions()
        // Outside servers go through the app's gateway and its rules, never through Codex's own config (CodexMCP).
        if account.provider == .codex { run.prefix = CodexMCP.off(account) }
        let coordinatorOnly = workspace?.binding.coordinatorOnly == true
        let screenScope = (screen || answer != nil) && MacControl.enabled(account) && (workspace?.binding.origin ?? .member) == .member && !coordinatorOnly ? UUID() : nil
        if let scope = screenScope {
            // The Mac control session lives as long as the grant: its cards go to the answer's chat, Esc stops that answer.
            let name = account.name.hasPrefix(account.provider.title) ? account.name : "\(account.provider.title) (\(account.name))"
            MacControl.begin(scope, MacControl.Session(account: account, room: answer?.room ?? workspace?.room, speaker: answer?.speaker ?? name,
                                                       stop: answer?.stop ?? {}, note: answer?.note ?? { _ in }))
            run.screenTools = RunConditions.ScreenTools { ToolHub.shared.revoke(screen: scope); MacControl.end(scope) }
        }
        guard let workspace else {
            if let scope = screenScope {
                let plain = WorkspaceInvocation(binding: WorkspaceBinding(roots: []), room: UUID(), account: account)
                run.screenTools = RunConditions.ScreenTools(arguments: { original, directory in
                    guard let link = ToolHub.link(plain, screenScope: scope, screenOnly: true) else { return original }
                    return try link.screenArguments(provider: account.provider, original: original, directory: directory)
                }, finish: { ToolHub.shared.revoke(screen: scope); MacControl.end(scope) })
            }
            if account.provider == .gemini, AICapabilities.rule(account, .web) != .off {
                run.beforeStart = GeminiLinks.allowWeb
            }
            return run
        }
        // The arguments know who answers (the chat tools ask for it); file requests are read as before, without it.
        var answering = workspace
        answering.account = account
        answering.closedReads = Enterprise.closedReads(room: workspace.room, account: account)
        let knowledgeSandbox = answering.protectKnowledge(syncFolder: DeviceSync.configuredFolder)
        let project = workspace.binding.projectRunID != nil
        let terminalAllowed = AICapabilities.rule(account, .terminal) != .off
        let fullAccessWithTerminal = workspace.binding.fullAccessActive && terminalAllowed
        let policyFallback = fullAccessWithTerminal && answering.codexFullAccessBlocked
        let guarded = fullAccessWithTerminal && !policyFallback
        let nativeCards = [.claude, .codex].contains(account.provider) && !guarded && (workspace.binding.origin ?? .member) == .member
        let cardCredentialsOff = nativeCards && terminalAllowed
        let codexCredentialsOff = account.provider == .codex && (guarded || cardCredentialsOff)
        if codexCredentialsOff {
            // AutoGuard's zsh startup applies the credential settings after the profiles. Do not replay a snapshot.
            run.prefix += ["-c", "allow_login_shell=false", "-c", "features.shell_snapshot=false"]
        }
        // Project work: one cancellable process group (project_process.py), stopped as a whole at the end.
        if project {
            run.wrapper = ["/usr/bin/python3", WorkspaceInvocation.resources.appendingPathComponent("project_process.py").path]
            run.processGroup = true
            run.thinkHard = true
        }
        run.environment = { base in
            var environment = base
            if project { environment["AI_ILLUMINATI_PROJECT_PROCESS"] = "1" }
            if codexCredentialsOff { return FullAutoGuard.codexEnvironment(environment, guarded: guarded) }
            if guarded { return FullAutoGuard.environment(environment) }
            if cardCredentialsOff { return FullAutoGuard.credentialsOff(environment) }
            return environment
        }
        if workspace.binding.fullAccessActive && !guarded {
            // Keep the card-mode launch if the terminal or managed policy blocks full access at setup.
            answering.binding.fullAuto = false
            answering.binding.fullAccess = false
        }
        if account.provider == .codex { run.codexApprovalPolicyForRequests = answering.codexApprovalPolicyForRequests }
        // Claude's and Codex's own permission questions go to the chat's approval card (AskLink.native); full access asks
        // nothing. A managed Codex fallback asks only while the auto-approval timer is active.
        if nativeCards {
            let context = ToolContext(room: workspace.room, roots: workspace.binding.roots, projectRun: workspace.binding.projectRunID,
                                      projectGeneration: workspace.binding.projectGeneration, asker: account,
                                      turn: MemoryLink.shared.newestTurn(workspace.room))
            let project = workspace.binding.project
            // What the user allowed for this chat or always in its project: Claude does not ask it again (none while
            // Settings by AI turns its outside sandbox off).
            answering.allowRules = PermissionRules.shared.rules(room: workspace.room, project: project, asker: account)
            if run.codexApprovalPolicyForRequests != nil, !policyFallback || AutoApproval.active() {
                let handler = AskLink.shared.nativeHandler(context: context, readsOnly: answering.readsOnly, project: project, allowRules: answering.allowRules)
                run.permission = { question in
                    guard !policyFallback || AutoApproval.active() else { return .deny("The auto-approval timer is off.") }
                    return handler(question)
                }
            }
        }
        if !knowledgeSandbox.isEmpty { run.wrapper = (run.wrapper ?? []) + knowledgeSandbox }
        if account.isLocal, workspace.binding.origin != .consulted, !coordinatorOnly {
            var context = ToolContext(room: workspace.room, roots: workspace.binding.roots,
                                      projectRun: workspace.binding.projectRunID, projectGeneration: workspace.binding.projectGeneration, asker: account,
                                      turn: MemoryLink.shared.newestTurn(workspace.room), origin: workspace.binding.origin ?? .member)
            context.allowsSkillEdits = workspace.binding.allowsSkillEdits != false
            let call: (String, [String: Any]) -> String = { name, arguments in
                let result = SkillLink.shared.call(name, arguments, context: context)
                return (result["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
            }
            run.readSkill = { call("skill_read", ["name": $0]) }
            if SkillLink.shared.tools(context: context).contains(where: {
                let name = $0["name"] as? String
                return name == "skill_save" || name == "skill_delete"
            }) {
                run.editSkill = call
            }
        }
        // A local model with hands (Settings by AI, on unless turned off): the file bridge of the same folders, rules and
        // backup as the CLIs, opened when its answer starts and closed when it ends, and stage 8's tools around it
        // (LocalToolsApp). AIRuntime's LocalHands decides nothing about permissions. A plain chat works in its own folder.
        func plain(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.path }
        let own = plain(AccountStore.supportDir + "/chats/\(workspace.room.uuidString).work/files"), spaces = plain(SpaceStore.root.path)
        let linked = workspace.binding.roots.filter { $0.directory && ![own, spaces].contains(plain($0.path)) }
        if account.isLocal, LocalHands.enabled(account) {
            run.hands = { cancellation, size in
                let directory = NativeSessions.directory(workspace.room)
                guard let bridge = try? answering.fileBridge(in: directory, tools: ToolHub.workspaceLink, cancellation: cancellation) else { return nil }
                let roots = workspace.binding.roots.filter(\.directory).map(\.path)
                let folder = workspace.binding.project?.root
                    ?? linked.first { $0.writable == true }?.path ?? linked.first?.path ?? roots.first { plain($0) == own } ?? directory.path
                // patch and write_file only when the folder it works in may be changed (not when only the chat's folder may).
                // A small model (about 4B) only looks: reading and finding files and the web, no writing, terminal, test or the
                // app's other tools (memory, TODOs, other AIs), whatever its switches say (the user's call on 2026-12-03).
                let small = size == .small
                let writes = !small && !coordinatorOnly && answering.writes && workspace.binding.roots.contains { plain($0.path) == plain(folder) && $0.writable == true }
                if coordinatorOnly {
                    return LocalHands.Tools(folder: folder, others: [], writes: false,
                                            call: { bridge.call($0, $1) }, offered: bridge.offered, listed: small ? [] : bridge.listed, close: bridge.close)
                }
                let extra = LocalToolsApp(account: account, room: workspace.room, roots: roots, folder: folder,
                                          shell: small ? nil : answering.localShell, cancellation: cancellation)
                let offered = (bridge.offered + extra.offered).filter { !small || LocalToolsApp.looking.contains($0) }
                return LocalHands.Tools(folder: folder, others: roots.filter { $0 != folder }, writes: writes,
                                        call: { name, arguments in
                                            guard offered.contains(name) || !small else { return LocalAgent.Output("{\"error\": \"\(name) is not offered to this model.\"}", failed: true) }
                                            return extra.call(name, arguments) ?? bridge.call(name, arguments)
                                        }, offered: offered, listed: small ? [] : bridge.listed, close: bridge.close)
            }
        }
        run.folders = RunConditions.Folders(directory: NativeSessions.directory(workspace.room),
            arguments: { try answering.arguments(provider: account.provider, original: $0, directory: $1, web: $2,
                tools: { ToolHub.link($0, screenScope: screenScope) },
                screenTools: { invocation in screenScope.flatMap { ToolHub.link(invocation, screenScope: $0, screenOnly: true) } }) },
            read: { try workspace.readRequests($0, directory: $1, token: $2, tools: ToolHub.workspaceLink) })
        return run
    }
}

extension GeminiLinks {
    // Gemini (agy) can open YouTube links: in one-shot mode it cannot ask for permission, so agy needs
    // an allow rule in ~/.gemini/antigravity-cli/settings.json. agy reads the page (title, channel,
    // description), it does not watch the video. Rules are only added, never removed; the file is
    // backed up once, and left alone if it cannot be read. Only for plain chat (no linked folders).
    // "read_url(*)" lets it open any page it finds with its web search (read only; commands stay blocked).
    static let rules = ["read_url(*)", "read_url(youtube.com)", "read_url(www.youtube.com)", "read_url(m.youtube.com)", "read_url(youtu.be)"]

    static func allowWeb() {
        let path = Login.home + "/.gemini/antigravity-cli/settings.json"
        var settings: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: path) {
            guard let data = FileManager.default.contents(atPath: path),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            settings = json
        }
        var permissions = settings["permissions"] as? [String: Any] ?? [:]
        var allow = permissions["allow"] as? [String] ?? []
        let missing = rules.filter { !allow.contains($0) }
        guard !missing.isEmpty else { return }
        let backup = path + ".backup-before-ai-illuminati"
        if FileManager.default.fileExists(atPath: path), !FileManager.default.fileExists(atPath: backup) {
            try? FileManager.default.copyItem(atPath: path, toPath: backup)
        }
        allow += missing
        permissions["allow"] = allow
        settings["permissions"] = permissions
        if let data = try? JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys]) {
            try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
            NSLog("AI Illuminati: added to agy settings: \(missing.joined(separator: ", "))")
        }
    }
}

// Stage 8 of docs/LOCAL_AGENT_PLAN.md: the tools a local model's loop gets beside the file bridge, each by the same rule
// a CLI's own tool has: finding files only in the answer's folders (FileFinder), the terminal where a CLI gets a shell
// (WorkspaceInvocation.localShell, with Full Auto's guards: no Git credentials, rm to the Trash), the web where the AI's
// web switch is on (Settings by AI). web_search asks SearXNG on this Mac first; while it is not ready (being installed,
// stopped) a cloud AI that may search and may see this chat (Enterprise lock) searches instead, on its subscription.
struct LocalToolsApp {
    let account: Account, room: UUID, roots: [String], folder: String
    let shell: LocalShell.Setup?
    let cancellation: DebateCancellation?
    var web: Bool { AICapabilities.rule(account, .web) != .off }

    // What a small model may use: the file bridge's reading (read_document behind read_file and search_files), finding, the web.
    static let looking: Set<String> = ["read_document", "list_files", "search_files", "find_files", "list_dir", "spotlight_search", "web_search", "web_fetch"]

    var offered: [String] {
        ["find_files", "list_dir", "spotlight_search", "check_syntax"] + (shell == nil ? [] : ["terminal"]) + (web ? ["web_search", "web_fetch"] : [])
    }

    // nil: not one of these, the bridge answers.
    func call(_ name: String, _ arguments: [String: Any]) -> LocalAgent.Output? {
        switch name {
        case "find_files": return FileFinder.find(arguments, roots: roots, base: folder)
        case "list_dir": return FileFinder.list(arguments, roots: roots, base: folder)
        case "spotlight_search": return FileFinder.spotlight(arguments, roots: roots, base: folder)
        case "check_syntax":
            let path = URL(fileURLWithPath: arguments["path"] as? String ?? "", relativeTo: URL(fileURLWithPath: folder)).standardizedFileURL.path
            guard roots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else { return LocalAgent.Output("outside the linked folders", failed: true) }
            return LocalShell.syntax(path, cancellation: cancellation).map { LocalAgent.Output($0, failed: true) } ?? LocalAgent.Output("ok")
        case "terminal":
            guard var setup = shell else { return LocalAgent.Output("{\"error\": \"No terminal in this chat.\"}", failed: true) }
            guard let command = arguments["command"] as? String ?? arguments["cmd"] as? String, !command.isEmpty else {
                return LocalAgent.Output("{\"error\": \"terminal: 'command' is required.\"}", failed: true)
            }
            setup.environment = FullAutoGuard.environment(setup.environment)
            setup.denied.append(DeviceSync.configuredFolder.appendingPathComponent("knowledge").path)   // the synced memory and skills, as for the CLIs
            let seconds = (arguments["timeout"] as? Int) ?? Int(arguments["timeout"] as? String ?? "") ?? 180
            return LocalShell.run(command, setup: setup, timeout: TimeInterval(min(max(seconds, 1), 1800)), cancellation: cancellation)
        case "web_fetch": return web ? LocalWeb.fetch(arguments, cancellation: cancellation) : nil
        case "web_search":
            guard web else { return nil }
            let local = LocalWeb.search(arguments, cancellation: cancellation)
            return local.failed && cancellation?.isCancelled != true ? cloudSearch(arguments, why: local.text) : local
        default: return nil
        }
    }

    // A cloud AI's own web search for one query: one that may search (web switch), is picked automatically
    // (Auto, Settings by AI) and may see this chat; the next one when it fails (no usage left, logged out).
    func cloudSearch(_ arguments: [String: Any], why: String) -> LocalAgent.Output {
        guard let query = (arguments["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else {
            return LocalAgent.Output("{\"error\": \"web_search: 'query' is required.\"}", failed: true)
        }
        let limit = min(max((arguments["limit"] as? Int) ?? 8, 1), 20)
        let picks = UserDefaults.app.dictionary(forKey: "autoTeamPicks") as? [String: Bool] ?? [:]
        let lookup = { ChatLink.shared.conversations().first { $0.id == room } }
        // A chat that cannot be found is locked to nobody (as Discussion.lock(of:)): its query stays on this Mac.
        guard let chat = Thread.isMainThread ? lookup() : DispatchQueue.main.sync(execute: lookup) else {
            return LocalAgent.Output("{\"error\": \"web_search failed: \(why.replacingOccurrences(of: "\"", with: "'")) No cloud AI may search for this chat.\"}", failed: true)
        }
        let able = AccountStore.load().filter { $0.isCloud && AICapabilities.rule($0, .web) != .off
            && picks[$0.id] != false && Enterprise.permits($0, lock: chat.enterpriseLock) }
        let prompt = """
        Search the web for: \(query)

        Reply with up to \(limit) results, most useful first, each as:
        N. title
           URL
           one or two lines on what the page says
        Then one short paragraph that answers the query from those pages. Use only what you found and give the real URLs.
        """
        for cloud in able.prefix(2) {
            if cancellation?.isCancelled == true { break }
            if case .success(let text) = ModelHub.ask(cloud, ModelRequest(prompt: prompt, web: true, timeout: 240, run: RunConditions.app(cloud)), cancel: cancellation, progress: nil),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return LocalAgent.Output("[searched by \(cloud.provider.title) (\(cloud.name)): SearXNG on this Mac was not ready]\n" + text)
            }
        }
        return LocalAgent.Output("{\"error\": \"web_search failed: \(why.replacingOccurrences(of: "\"", with: "'")) No cloud AI could search instead.\"}", failed: true)
    }
}
