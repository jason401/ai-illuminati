import Foundation
import AIAccounts

// Gemini (`agy -p`): its pictures copied into a folder its prompt names, its folder of tool rules when the terminal or
// the web is off, its arguments, its answer (the last result event), the model its conversation log names and the
// pictures its image tool saved, moved as they were from Answerer.askOnce and Pictures.newGeminiImages (A5;
// tools/tests/gemini_cli.golden holds the launches from before the move). It sends no stream: the answer comes at the
// end. Its prompt's byte limit is ProviderTraits.maxPromptBytes (180,000), checked by Answerer before anything is made.
struct GeminiCLI: CLIAdapter {
    var binary: String? { ToolHome.agyInstalled ? ToolHome.path + "/.local/bin/agy" : nil }

    func place(_ setup: CLISetup) throws -> CLIPlace {
        let run = setup.run, session = setup.session, chatDirectory = setup.chatDirectory
        let terminalAllowed = setup.permissions.terminal, webAllowed = setup.permissions.web
        var place = CLIPlace(screenInRun: true)
        // Gemini reads pictures as files: copy them into a folder for this call and name them in the prompt.
        var pictures: URL?
        if !setup.images.isEmpty {
            let folder = chatDirectory.appendingPathComponent("gemini-pictures-\(UUID().uuidString)")
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                var paths: [String] = []
                for (n, url) in setup.images.enumerated() {
                    let copy = folder.appendingPathComponent("image-\(n + 1).png")
                    try FileManager.default.copyItem(at: url, to: copy)
                    paths.append(copy.path)
                }
                pictures = folder
                place.removed.append(folder)
                place.promptNote = "[Attached images] Open and look at these image files, in order (Image 1, Image 2, …): " + paths.joined(separator: ", ") + "\n\n"
            } catch { throw ModelFailure.failed("Could not prepare images for Gemini.") }
        }
        // Never put a launch-specific rule in a shared workspace or the user's agy settings.
        let restricted = !terminalAllowed || !webAllowed
            ? (run.folders?.directory ?? chatDirectory).appendingPathComponent("stateless-\(UUID().uuidString)")
            : nil
        if let restricted, run.folders == nil { place.removed.append(restricted) }
        // Gemini finds the Mac tools as a plugin of its working folder (WorkspaceInvocation.screenArguments): a folder
        // of this call, not the chat's own one, so nothing of it stays behind.
        let screen = setup.screen != nil && restricted == nil && session == nil && run.folders == nil
        place.directory = restricted ?? (screen ? setup.screen : nil) ?? (session == nil && run.folders == nil ? pictures : nil)
        place.arguments = {
            var arguments: [String] = []
            if let restricted {
                // Register the hook root before linked folders. Keep the previous plain chat root available.
                arguments += try GeminiLinks.restrictedArguments(in: restricted, terminal: terminalAllowed, web: webAllowed)
                if run.folders == nil && pictures == nil { arguments += ["--add-dir", chatDirectory.path] }
            }
            if let pictures { arguments += ["--add-dir", pictures.path] }
            if screen && pictures == nil { arguments += ["--add-dir", chatDirectory.path] }
            return arguments
        }
        return place
    }

    func arguments(_ call: CLICall) throws -> CLIArguments {
        let note = call.permissions.web ? GeminiLinks.toolNote : "[도구 안내] 웹 검색과 웹 페이지 읽기, 터미널 명령과 파일 수정은 이 실행에서 꺼져 있어요.\n\n"
        var arguments = ["-p", call.place.promptNote + (call.run.folders == nil ? note : "") + call.prompt, "--sandbox", "--disable-slash-commands",
                         "--print-timeout", "\(Int(call.timeout) - 10)s", "--output-format", "stream-json"]
        arguments = call.run.prefix + arguments
        arguments = try call.workspace(arguments)
        return CLIArguments(arguments: arguments, input: nil)
    }

    func environment(_ call: CLICall) -> [String: String] { [:] }

    // The last result line: agy's own shape or Claude's; without one, what agy said on stderr.
    func result(output: String, outFile: String, call: CLICall, end: CLIEnd) -> CLIAnswer {
        guard end.arguments.contains("--output-format") else { return .text(output) }
        let results = output.split(separator: "\n").compactMap { line -> [String: Any]? in
            guard let data = String(line).data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            if json["type"] as? String == "result" { return json }
            return GeminiEvents.result(json)
        }
        if let result = results.last, result["is_error"] as? Bool != true, let answer = result["result"] as? String { return .text(answer) }
        return .failed((results.last?["result"] as? String) ?? String(data: end.stderr, encoding: .utf8) ?? "Session response failed.")
    }

    // No stream (ProviderTraits.streams): Answerer starts no parser for Gemini.
    func streamEvent(_ json: [String: Any], into state: inout StreamState) {}

    // Its conversation log names the model; its output never does. "": checked, unknown.
    func reportedModel(_ output: String, events: Bool, ran: CLIRan) -> String? {
        Self.logged(output, home: AccountStore.home + "/.gemini/antigravity-cli/brain", since: ran.since, directory: ran.directory)
            ?? outputModel(output, events: events) ?? ""
    }
    func outputModel(_ output: String, events: Bool) -> String? { nil }

    func session(_ output: String) -> String? {
        CLIAdapters.one(CLIAdapters.events(output).map { event in
            ["system", "result"].contains(event["type"] as? String ?? "") ? event["session_id"] as? String : GeminiEvents.conversation(event)
        })
    }

    // Bind to the conversation this process named, never the newest log: agy starts a new one each call.
    static func logged(_ output: String, home: String, since: Date, directory: String) -> String? {
        guard let id = GeminiCLI().session(output) else { return nil }
        let file = URL(fileURLWithPath: home).appendingPathComponent(id + "/.system_generated/logs/transcript.jsonl")
        guard let rows = CLILog.rows(file) else { return nil }
        let replies = rows.filter { $0["type"] as? String == "PLANNER_RESPONSE" }
        guard let last = replies.last, let model = last["model"] as? String, CloudModels.valid(model) else { return nil }
        return model
    }

    // agy keeps one folder per conversation; its images lie at the top (scratch/ and .system_generated/ are not pictures).
    static var brain: URL { URL(fileURLWithPath: AccountStore.home + "/.gemini/antigravity-cli/brain") }
    func newPictures(_ account: Account, since: Date, sessions: Set<String>?) -> [URL] {
        let conversations = sessions.map { Set($0.map { $0.lowercased() }) }
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey, .isDirectoryKey]
        let after = since.addingTimeInterval(-2), files = FileManager.default
        func changed(_ url: URL) -> Date? {
            (try? url.resourceValues(forKeys: Set(keys))).flatMap(\.contentModificationDate).flatMap { $0 >= after ? $0 : nil }
        }
        var found: [(URL, Date)] = []
        for folder in (try? files.contentsOfDirectory(at: Self.brain, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
            where conversations.map({ $0.contains(folder.lastPathComponent.lowercased()) }) ?? (changed(folder) != nil) {
            for url in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
                where ["png", "jpg", "jpeg", "webp"].contains(url.pathExtension.lowercased())
                    && (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                if let date = changed(url) { found.append((url, date)) }
            }
        }
        return found.sorted { $0.1 < $1.1 }.map(\.0)
    }

    func appServer(_ arguments: [String], call: CLICall) -> CodexAppServer.Plan? { nil }
    func promptNotes(terminal: Bool) -> String { "" }
    func unlogged(watched: Bool, run: RunConditions, session: Bool) -> Bool { false }   // agy keeps every conversation
    var streamsText: Bool { false }

    // agy refuses --effort next to a picked model, whose name already holds its level ("gemini-3.8-flash-low") or which
    // has none (Orchestrator): the model decides then. Its default model (Gemini 4 Neon) refuses max (2026-11-22).
    func withModel(_ arguments: [String], model: String) -> [String] { arguments + ["--model", model] }
    func withEffort(_ arguments: [String], level: String, model: String?) -> [String] {
        model == nil ? arguments + ["--effort", level] : arguments
    }
    func effortLevels(_ account: Account, model: String?) -> [String] { model == nil ? Array(CloudEffort.all.prefix(4)) : [] }
    var effortOrder: [String] { CloudEffort.all }
    func takes(effort level: String) -> Bool { CloudEffort.all.contains(level) }
    var fixedModels: [CloudModels.Choice] { [] }   // agy lists them (CloudModelCatalog)
    func readsScreen(model: String) -> Bool { false }   // it reads pictures through a tool
    // Only while Google is reachable (agy opens a browser sign-in when its login cannot renew), with no level.
    func quickPick(_ models: () -> [String], googleReachable: () -> Bool) -> (model: String?, effort: String?)? {
        googleReachable() ? (CloudPick.smallModel(models()), nil) : nil
    }
    var tokenLog: TokenLog? { TokenLedger.geminiLog }
    func appUsage(_ json: [String: Any], into usage: inout CLIUsage) {}   // its calls always leave a log
}

// Gemini (agy) reads web pages only with an allow rule in its own settings; the app adds it (RunConditionsApp.swift:
// `GeminiLinks.allowWeb`, through `RunConditions.beforeStart`). Here only what the AI is told.
// agy (1.5.13+, maybe earlier) ends its stream-json with {"event":"result","result":{"status","response","error"}},
// not Claude's {"type":"result"}: unread, every Gemini answer became "Could not respond". Read as Claude's shape.
enum GeminiEvents {
    static func result(_ json: [String: Any]) -> [String: Any]? {
        guard json["event"] as? String == "result", let body = json["result"] as? [String: Any] else { return nil }
        let ok = body["status"] as? String == "SUCCESS"
        let text = ok ? body["response"] : (body["error"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? body["status"]
        return ["type": "result", "is_error": !ok, "result": text as? String ?? "", "session_id": body["conversation_id"] ?? ""]
    }

    // The conversation this process started: its init line, or the result.
    static func conversation(_ json: [String: Any]) -> String? {
        if json["event"] as? String == "init" { return json["conversation_id"] as? String }
        return result(json)?["session_id"] as? String
    }
}

public enum GeminiLinks {
    public static let toolNote = """
    [도구 안내] 웹 검색(search_web)과 웹 페이지 읽기(read_url)를 쓸 수 있어요. 터미널 명령과 파일 수정은 \
    막혀 있으니 시도하지 마세요. 유튜브는 영상 페이지(제목, 채널, 설명란)만 읽을 수 있고 영상 자체는 \
    볼 수 없어요. 내용을 어디서 얻었는지 밝히세요.


    """

    // agy's permission list covers URL reads but has no search action. A workspace hook can deny both.
    static func restrictedArguments(in directory: URL, terminal: Bool, web: Bool) throws -> [String] {
        var blocked: [String] = [], deny: [String] = []
        if !terminal {
            blocked += ["run_command", "send_command_input"]
            deny += ["command(*)", "unsandboxed(*)"]
        }
        if !web {
            blocked += ["search_web", "read_url_content", "read_url", "browser_.*", "open_browser_url"]
            deny += ["read_url(*)", "execute_url(*)"]
        }
        let hook: [String: Any] = ["matcher": blocked.joined(separator: "|"), "hooks": [
            ["type": "command", "command": #"/usr/bin/printf '%s\n' '{"decision":"deny","reason":"This tool is turned off for all AIs in the app settings (What AIs can use)."}'"#]
        ]]
        let folder = directory.appendingPathComponent(".agents", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONSerialization.data(withJSONObject: ["illuminati-capabilities": ["PreToolUse": [hook]]])
        try data.write(to: folder.appendingPathComponent("hooks.json"), options: .atomic)

        // Keep the user's permission lists when supplying a session-only override.
        let settingsURL = URL(fileURLWithPath: AccountStore.home + "/.gemini/antigravity-cli/settings.json")
        var permissions: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: settingsURL.path),
           let settings = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any] {
            permissions = settings["permissions"] as? [String: Any] ?? [:]
        }
        permissions["deny"] = (permissions["deny"] as? [String] ?? []) + deny
        let settings = try JSONSerialization.data(withJSONObject: ["permissions": permissions])
        return ["--add-dir", directory.path, "--settings", String(decoding: settings, as: UTF8.self)]
    }
}
