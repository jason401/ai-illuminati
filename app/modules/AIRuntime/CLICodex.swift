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

    // Its thread log names the model (turn_context); the events only as a fallback; "": checked, unknown.
    func reportedModel(_ output: String, events: Bool, ran: CLIRan) -> String? {
        Self.logged(output, home: ran.environment["CODEX_HOME"] ?? ran.account.dir ?? AccountStore.home + "/.codex",
                    since: ran.since, directory: ran.directory)
            ?? outputModel(output, events: events) ?? ""
    }

    // Its assistant events may name the model.
    func outputModel(_ output: String, events: Bool) -> String? {
        guard events else { return nil }
        var found: String?
        for line in output.split(separator: "\n") {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            let type = json["type"] as? String
            let item = json["item"] as? [String: Any]
            if type == "turn.started" || (type == "item.completed" && item?["type"] as? String == "agent_message") {
                // Reset on a later answer with no model: an earlier step's model may have changed.
                found = (json["model"] ?? item?["model"]) as? String
            }
        }
        return found.flatMap { CloudModels.valid($0) ? $0 : nil }
    }

    func session(_ output: String) -> String? {
        CLIAdapters.one(CLIAdapters.events(output).map { $0["type"] as? String == "thread.started" ? $0["thread_id"] as? String : nil })
    }

    // Bind to the thread this process named, never the newest log: resumed sessions identify the model only through this
    // invocation's turn_context.
    static func logged(_ output: String, home: String, since: Date, directory: String) -> String? {
        guard let id = CodexCLI().session(output) else { return nil }
        let root = URL(fileURLWithPath: home)
        var matches: [URL] = []
        for folder in ["sessions", "archived_sessions"] {
            guard let walk = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in walk where file.lastPathComponent.lowercased().hasSuffix(id.lowercased() + ".jsonl") { matches.append(file) }
        }
        guard matches.count == 1, let rows = CLILog.rows(matches[0]),
              let meta = rows.first(where: { $0["type"] as? String == "session_meta" })?["payload"] as? [String: Any],
              (meta["id"] as? String)?.lowercased() == id.lowercased(), let cwd = meta["cwd"] as? String,
              URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path == URL(fileURLWithPath: directory).resolvingSymlinksInPath().path else { return nil }
        let turns = rows.filter { row in
            guard row["type"] as? String == "turn_context", let stamp = row["timestamp"] as? String,
                  let date = CLILog.date(stamp) else { return false }
            return date >= since
        }
        // More than one new turn could be concurrent resumes of the same thread: attribute neither.
        guard turns.count == 1, let payload = turns[0]["payload"] as? [String: Any],
              let model = payload["model"] as? String, CloudModels.valid(model) else { return nil }
        return model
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
    // A session runs `exec resume` without --ephemeral; a watched call outside the screen drops it (arguments).
    func unlogged(watched: Bool, run: RunConditions, session: Bool) -> Bool { !session && !(watched && run.screenTools == nil) }
    var streamsText: Bool { false }   // finished steps only

    // Model and level as top-level -c options in front, which `exec` and `exec resume` both honor.
    func withModel(_ arguments: [String], model: String) -> [String] { ["-c", "model=\"\(model)\""] + arguments }
    func withEffort(_ arguments: [String], level: String, model: String?) -> [String] {
        ["-c", "model_reasoning_effort=\"\(level)\""] + arguments
    }

    // Codex advertises effort IDs with each model. Keep familiar levels ranked and accept new IDs as offered.
    static let rank = ["none", "minimal"] + CloudEffort.all
    var effortOrder: [String] { Self.rank }
    func takes(effort level: String) -> Bool { level.range(of: #"\A[a-z][a-z0-9_-]{0,39}\z"#, options: .regularExpression) != nil }

    private func ordered(_ efforts: [String]) -> [String] {
        let offered = efforts.filter { takes(effort: $0) }
        var listed = Set(Self.rank)
        return Self.rank.filter(offered.contains) + offered.filter { listed.insert($0).inserted }
    }

    // Each model's levels in its catalog or cache (some add ultra); the model is the call's, else its config's, else the
    // catalog's default.
    func effortLevels(_ account: Account, model chosen: String?) -> [String] {
        let state = CloudModelCatalog.shared.read(account)
        let entries = state.entries ?? (state.failure == .signedOut || state.failure == .restricted || state.signingIn
            || (account.dir == nil && AccountStore.home != ToolHome.path) ? []
            : CloudModels.codexCache(account, after: state.loginStarted, includeHidden: true))
        let model = chosen ?? Self.configModel(account) ?? entries.first(where: { $0.isDefault == true })?.id
        if let model, let supported = entries.first(where: { $0.id == model })?.efforts {
            return ordered(supported)
        }
        let known = entries.compactMap(\.efforts).flatMap { $0 }
        return known.isEmpty ? Array(CloudEffort.all.prefix(5)) : ordered(known)
    }

    // The model Codex runs on Auto: its config file's top-level `model = "…"`, when there is one.
    static func configModel(_ account: Account) -> String? {
        guard account.dir != nil || AccountStore.home == ToolHome.path else { return nil }
        guard let text = try? String(contentsOfFile: account.codexHome + "/config.toml", encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { return nil }   // tables start: no top-level model
            guard let match = line.range(of: #"^model\s*=\s*"([^"]+)"$"#, options: .regularExpression) else { continue }
            let name = line[match].split(separator: "\"").dropFirst().first.map(String.init)
            return name.flatMap { CloudModels.valid($0) ? $0 : nil }
        }
        return nil
    }

    var fixedModels: [CloudModels.Choice] { [] }   // its app-server lists them (CloudModelCatalog)
    func readsScreen(model: String) -> Bool { Set(CloudResolver.parts(model)).isDisjoint(with: ["image", "audio", "realtime", "tts", "transcribe", "embedding", "search"]) }
    func quickPick(_ models: () -> [String], googleReachable: () -> Bool) -> (model: String?, effort: String?)? {
        (CloudPick.smallModel(models()), "low")
    }
    var tokenLog: TokenLog? { TokenLedger.codexLog }

    // `thread.started` names the thread; each `turn.completed` adds its usage.
    func appUsage(_ json: [String: Any], into usage: inout CLIUsage) {
        switch json["type"] as? String {
        case "thread.started"?:
            usage.session = json["thread_id"] as? String ?? usage.session
        case "turn.completed"?:
            guard let u = json["usage"] as? [String: Any] else { return }
            let cached = CLIUsage.int(u["cached_input_tokens"])
            usage.counts += TokenCounts(input: max(CLIUsage.int(u["input_tokens"]) - cached, 0), cacheRead: cached, output: CLIUsage.int(u["output_tokens"]),
                                        reasoning: u["reasoning_output_tokens"] != nil ? CLIUsage.int(u["reasoning_output_tokens"]) : nil)
            usage.found = true
        default: return
        }
    }
}
