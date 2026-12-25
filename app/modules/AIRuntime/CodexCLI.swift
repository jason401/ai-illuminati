import Foundation
import AIAccounts
import AILocalization

// Codex (`codex exec`): its arguments, the app-server choice, its answer (the -o file), its JSON events, the model its log
// names and the pictures its image tool saved, moved as they were from Answerer.askOnce, StreamParser and
// Pictures.newCodexImages (A4; tools/tests/codex_cli.golden holds the launches from before the move). Answerer runs
// app-server (CodexTurn) itself.
struct CodexCLI: CLIAdapter {
    var binary: String? { CodexUsage.binary }
    func place(_ setup: CLISetup) throws -> CLIPlace { CLIPlace() }

    func arguments(_ call: CLICall) throws -> CLIArguments {
        let run = call.run, web = call.web, searchOnly = call.searchOnly, session = call.session, images = call.images, prompt = call.prompt
        let outFile = call.outFile, webAllowed = call.permissions.web, terminalAllowed = call.permissions.terminal
        // --search belongs before "exec" (it is a top-level option).
        let search = web && !searchOnly ? ["--search"] : []
        let disabledSearch = webAllowed ? [] : ["-c", "web_search=\"disabled\""]
        let cachedSearch = searchOnly ? ["-c", "web_search=\"cached\""] : []
        let disabledShell = terminalAllowed && run.screenTools?.arguments == nil && !searchOnly ? [] : ["-c", "features.shell_tool=false"]
        var arguments = disabledShell + disabledSearch + cachedSearch + search + ["exec", "--skip-git-repo-check", "--sandbox", "read-only", "--ephemeral",
                         "--color", "never", "-C", call.chatDir, "-o", outFile, prompt]
        if let session {
            arguments = disabledShell + ["-c", "sandbox_mode=\"read-only\"", "-c", "approval_policy=\"never\"",
                         "-c", web ? (searchOnly ? "web_search=\"cached\"" : "web_search=\"live\"") : "web_search=\"disabled\""]
            if let system = session.system { arguments += ["-c", "developer_instructions=" + Answerer.tomlString(system)] }
            arguments.append("exec")
            if session.resume { arguments += ["resume"] }
            arguments += ["--json", "--skip-git-repo-check", "-o", outFile]
            if session.resume { arguments.append(session.id) }
            arguments.append(prompt)
        }
        arguments = run.prefix + arguments
        // Stream: Codex's JSON events carry each finished step.
        if call.streamed && !arguments.contains("--json"), let exec = arguments.firstIndex(of: "exec") {
            arguments.insert("--json", at: exec + 1)
        }
        arguments = try call.workspace(arguments)
        if !images.isEmpty {
            arguments.removeLast()
            for url in images { arguments += ["--image", url.path] }
            arguments += ["--", prompt]
        }
        arguments[arguments.count - 1] = "-"
        let inputData = Data(prompt.utf8)
        // A call that leaves no session log returns its usage as JSON, recorded by Answerer (TokenLedger.recordApp).
        // Codex JSON events omit the model; visible answers need its turn_context log.
        // Auxiliary calls without progress keep their ephemeral usage-recording behavior.
        if call.watched && run.screenTools == nil { arguments.removeAll { $0 == "--ephemeral" } }
        let unlogged = arguments.contains("--ephemeral")
        if unlogged && !arguments.contains("--json"), let exec = arguments.firstIndex(of: "exec") { arguments.insert("--json", at: exec + 1) }
        return CLIArguments(arguments: arguments, input: inputData, unlogged: unlogged)
    }

    // With progress: app-server instead of exec, so its approval requests reach the caller (CodexAppServer). Decided on
    // the final arguments (after the model and effort); Answerer runs it.
    func appServer(_ arguments: [String], call: CLICall) -> CodexAppServer.Plan? {
        let codexPermission = call.run.codexApprovalPolicyForRequests == nil ? nil : call.run.permission
        let approvalForRequests = codexPermission == nil ? nil : call.run.codexApprovalPolicyForRequests
        return call.streamed ? CodexAppServer.plan(arguments, approvalForRequests: approvalForRequests) : nil
    }

    func environment(_ call: CLICall) -> [String: String] { [:] }

    // The -o file holds the answer; without it, what the tool printed. (An app-server turn's answer is Answerer's.)
    func result(output: String, outFile: String, call: CLICall, end: CLIEnd) -> CLIAnswer {
        .text((try? String(contentsOfFile: outFile, encoding: .utf8)) ?? output)
    }

    func streamEvent(_ json: [String: Any], into state: inout StreamState) {
        guard let item = json["item"] as? [String: Any], let kind = item["type"] as? String else { return }
        if json["type"] as? String == "item.completed", kind == "agent_message", let message = item["text"] as? String {
            state.text = message
            state.report(.text(state.text))
        } else if json["type"] as? String == "item.started" {
            switch kind {
            case "command_execution": state.report(.activity(L("명령 실행 중…", "Running a command…")))
            case "mcp_tool_call": state.report(.activity(StreamParser.activity(tool: item["tool"] as? String ?? "tool")))
            case "web_search": state.report(.activity(StreamParser.activity(tool: "web_search")))
            case "file_change": state.report(.activity(StreamParser.activity(tool: "file_change")))
            default: break
            }
        }
    }

    // Its thread log names the model (turn_context); the events only as a fallback.
    func reportedModel(_ output: String, events: Bool, ran: CLIRan) -> String? {
        CloudModels.logged(output, provider: .codex, home: ran.environment["CODEX_HOME"] ?? ran.account.dir ?? AccountStore.home + "/.codex",
                           since: ran.since, directory: ran.directory)
            ?? CloudModels.reported(output, provider: .codex, events: events)
    }

    // generated_images/<thread>/…: with `sessions`, only those threads' folders.
    func newPictures(_ account: Account, since: Date, sessions: Set<String>?) -> [URL] {
        let folder = URL(fileURLWithPath: account.codexHome).appendingPathComponent("generated_images")
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        var found: [(URL, Date)] = []
        for root in sessions.map({ $0.sorted().map { folder.appendingPathComponent($0) } }) ?? [folder] {
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { continue }
            for case let url as URL in walker where ["png", "jpg", "jpeg", "webp"].contains(url.pathExtension.lowercased()) {
                let values = try? url.resourceValues(forKeys: Set(keys))
                if values?.isRegularFile == true, let date = values?.contentModificationDate, date >= since.addingTimeInterval(-2) {
                    found.append((url, date))
                }
            }
        }
        return found.sorted { $0.1 < $1.1 }.map(\.0)
    }

    func promptNotes(terminal: Bool) -> String { "" }
}
