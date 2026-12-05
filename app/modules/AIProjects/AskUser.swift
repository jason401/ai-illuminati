import Foundation
import AIAccounts
import AILocalization
import AIRuntime
import AIWorkspace

// The approval timer (the user's choice, 2026-12-04): switched on for a while (2 or 4 hours…), a card the app may settle
// waits `grace` (5 minutes) for the user, then the app allows it. Only cards made with `autoApprove`: never stable,
// outside MCP tools, Mac control, Mendeley or anything else that leaves the Mac or cannot be undone.
public enum AutoApproval {
    public static let untilKey = "autoApprovalUntil"
    public static var grace: TimeInterval = 300   // tests shorten it
    public static let choices: [TimeInterval] = [3600, 2 * 3600, 4 * 3600, 8 * 3600]
    public static var until: Date? {
        let seconds = UserDefaults.app.double(forKey: untilKey)
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }
    public static func active(_ now: Date = Date()) -> Bool { (until ?? .distantPast) > now }
    public static let choiceKey = "autoApprovalChoice"   // the length last picked, for the ✓ in Settings and the chat's chip
    public static func start(_ seconds: TimeInterval, now: Date = Date()) {
        UserDefaults.app.set(seconds, forKey: choiceKey)
        UserDefaults.app.set(now.addingTimeInterval(seconds).timeIntervalSince1970, forKey: untilKey)
    }
    public static func stop() { UserDefaults.app.removeObject(forKey: untilKey) }
    // "2시간" for a choice, "1시간 52분" for what is left: the same words in Settings and the chat's chip.
    public static func hours(_ seconds: TimeInterval) -> String { L("\(Int(seconds / 3600))시간", "\(Int(seconds / 3600)) h") }
    public static func left(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded(.up))
        return minutes >= 60 ? L("\(minutes / 60)시간 \(minutes % 60)분", "\(minutes / 60) h \(minutes % 60) min") : L("\(minutes)분", "\(minutes) min")
    }
    // When the app would allow this card by itself; nil: it waits for the user.
    public static func at(_ request: ProjectApproval, now: Date = Date()) -> Date? {
        guard request.autoApprove, active(now) else { return nil }
        let at = request.created.addingTimeInterval(grace)
        return request.deadline.map { at < $0 } ?? true ? at : nil
    }
    // Commands the app never allows by itself (they need the user even with the timer on): passwords and the Keychain,
    // the remote, mail, and settings or disks of the whole Mac.
    static func userOnly(_ command: String) -> Bool {
        let rules = [#"(^|[\s;&|(`])(sudo|security|gh|osascript|mail|sendmail|launchctl|diskutil|csrutil|dscl|passwd|shutdown|reboot)(\s|$)"#,
                     #"git\s+(\S+\s+)*push"#, #"defaults\s+(write|delete)"#, #"rm\s+-\S*[rf]\S*\s+(/|~/?)(\s|$)"#]
        return rules.contains { command.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
    }
}

// ask_user and run_outside_sandbox: every answering AI (Claude, ChatGPT, Gemini, a local model with tools) asks through the
// app's approval card instead of stopping when its work is blocked on the user. The CLIs' own permission prompts cannot
// reach the app (headless), so the AI calls these tools; what the card allows runs here, as the user, outside the CLI's sandbox.
public final class AskLink: ToolProvider {
    public static let shared = AskLink()
    public var active: Bool { true }
    // The chat's stop for a room's answer (Esc, Stop): the card goes and the command ends with it. Set by the chat side.
    public var answerToken: ((UUID) -> DebateCancellation?)?
    static let maxCards = 3   // per answer, so a stuck AI does not flood the user
    public static var plainWait: TimeInterval = 600   // a plain chat answer has 15 minutes in all; tests shorten it
    static let projectWait: TimeInterval = 3300 // under the bridge's 3610 seconds
    private let lock = NSLock()
    private var asked: [String: Int] = [:]

    public func tools() -> [[String: Any]] { [] }
    // Settings by AI: "Outside sandbox" off, or the terminal off, takes the tool away and stops a card already waiting.
    // Checked while the card waits and again before running, by the account's ID: the user may switch it off meanwhile.
    static func outsideAllowed(_ asker: Account?) -> Bool {
        guard let asker else { return true }
        return AICapabilities.rule(asker, .terminal) != .off && AICapabilities.rule(asker, .outside) != .off
    }
    static let outsideOff = "Running outside the sandbox is turned off for this AI in Settings by AI (Outside sandbox or Terminal). Do not try another way: continue without it and list the command at the end of your reply for the user."

    public func tools(context: ToolContext) -> [[String: Any]] {
        guard context.origin == .member else { return [] }
        let outside = Self.outsideAllowed(context.asker)
        let string: [String: Any] = ["type": "string"]
        func tool(_ name: String, _ description: String, _ props: [String: Any], _ required: [String]) -> [String: Any] {
            ["name": name, "description": description, "inputSchema": ["type": "object", "properties": props, "required": required, "additionalProperties": false]]
        }
        return ([
            tool("ask_user", "Ask the user to allow or refuse something only they can decide, as an approval card (Mac chat, inbox, iPhone). Use it instead of stopping or ending your answer when you are blocked on the user's permission or choice; it waits for the answer, then continue. Phrase it as one yes/no question; for a choice, ask whether to go with your recommendation. At most 3 per answer. Not for what you may decide yourself.",
                 ["question": string, "why": ["type": "string", "description": "Why you cannot decide this yourself"],
                  "reversible": ["type": "boolean", "description": "true if what you will do can be undone"],
                  "recommended": ["type": "string", "description": "What you will do if allowed"]], ["question", "why", "reversible"]),
            tool("run_outside_sandbox", "Run one shell command as the user outside your sandbox after the user's approval card: network, installs (brew, pip, npm), writes outside your folders, tools your sandbox blocks. Use it instead of giving up when a command fails for permission, network or sandbox reasons. zsh without startup files or Git credentials; rm moves files to the Trash. Returns exit status and output. Waits at most 45 minutes: for longer work use job_start. "
                 + L("push는 git_push로 요청하고, 인증이 필요한 private 저장소의 fetch나 clone은 사용자에게 직접 부탁하세요.",
                     "Use git_push to request a push, and ask the user to fetch or clone private repositories that require credentials."),
                 ["command": string, "why": string,
                  "folder": ["type": "string", "description": "Working folder: one of your linked folders or inside one (default: the project or chat folder)"],
                  "timeout_minutes": ["type": "integer", "description": "1-45, default 10"]], ["command", "why"])
        ]).filter { outside || $0["name"] as? String != "run_outside_sandbox" }
    }

    public func call(_ name: String, _ arguments: [String: Any], context: ToolContext) -> [String: Any] {
        guard context.origin == .member else { return ProjectTools.failure("Not available to an AI that was asked or called to a meeting.") }
        switch name {
        case "ask_user": return askUser(arguments, context)
        case "run_outside_sandbox": return runOutside(arguments, context)
        default: return ProjectTools.failure("Unknown tool: " + name)
        }
    }

    public enum Outcome: Equatable { case allowed, autoAllowed, refused, timedOut }

    // One card through ProjectCenter: the project turn's clock stops while it waits, and it ends with the answer.
    func card(_ title: String, _ detail: String, auto: Bool, allowLabel: String?, context: ToolContext, scopes: [ApprovalScope] = [],
              stillWanted: (() -> Bool)? = nil) -> (Outcome, DebateCancellation, ApprovalScope?) {
        let run = ProjectWork.run(for: context)
        let stop = answerToken
        let token = run?.attempt ?? stop.flatMap { stop in Self.onMain { stop(context.room) } } ?? DebateCancellation()
        var request = ProjectApproval(room: context.room, run: run?.id ?? UUID(), title: title, detail: detail)
        request.autoApprove = auto
        request.allowLabel = allowLabel
        request.scopes = scopes
        request.stillWanted = stillWanted
        let deadline = run.map { min($0.deadline, Date().addingTimeInterval(Self.projectWait)) } ?? Date().addingTimeInterval(Self.plainWait)
        run?.beginApproval(); defer { run?.endApproval() }
        let (outcome, scope) = ProjectCenter.shared.settle(request, token: token, deadline: deadline)
        run?.note(title + " → " + "\(outcome)" + (scope.map { " (\($0.rawValue))" } ?? ""))
        return (outcome, token, scope)
    }

    func counted(_ context: ToolContext) -> Bool {   // job_start counts with these
        let key = context.room.uuidString + (context.turn?.uuidString ?? "") + "\(context.projectGeneration ?? -1)"
        lock.lock(); defer { lock.unlock() }
        guard asked[key, default: 0] < Self.maxCards else { return false }
        asked[key, default: 0] += 1
        return true
    }

    private func askUser(_ arguments: [String: Any], _ context: ToolContext) -> [String: Any] {
        let question = (arguments["question"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let why = (arguments["why"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, question.count <= 1000, !why.isEmpty, why.count <= 1000 else { return ProjectTools.failure("Give a question and why you cannot decide it yourself (each up to 1000 characters).") }
        guard counted(context) else { return ProjectTools.failure("This answer already asked \(Self.maxCards) times. Decide yourself or list the open question at the end of your reply.") }
        let reversible = arguments["reversible"] as? Bool == true
        var detail = question + "\n\n" + L("AI가 정하지 못하는 이유: ", "Why the AI cannot decide: ") + why
        if let recommended = arguments["recommended"] as? String, !recommended.isEmpty { detail += "\n" + L("허용하면: ", "If allowed: ") + String(recommended.prefix(1000)) }
        detail += "\n" + (reversible ? L("되돌릴 수 있음", "Can be undone") : L("되돌릴 수 없음 · 자동 승인 안 함", "Cannot be undone · never auto-approved"))
        let (outcome, _, _) = card(L("AI의 질문", "Question from the AI"), detail, auto: reversible, allowLabel: nil, context: context)
        return Self.reply(outcome, done: nil)
    }

    private func runOutside(_ arguments: [String: Any], _ context: ToolContext) -> [String: Any] {
        let command = (arguments["command"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let why = (arguments["why"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, command.count <= 4000, !command.contains("\0"), !why.isEmpty, why.count <= 1000 else { return ProjectTools.failure("Give the command (up to 4000 characters) and why it is needed.") }
        guard Self.outsideAllowed(context.asker) else { return ProjectTools.failure(Self.outsideOff) }
        guard let folder = Self.folder(arguments["folder"] as? String, context) else { return ProjectTools.failure("The folder must be one of your linked folders or inside one.") }
        guard counted(context) else { return ProjectTools.failure("This answer already asked \(Self.maxCards) times. List the commands for the user at the end of your reply instead.") }
        let minutes = max(1, min(45, arguments["timeout_minutes"] as? Int ?? 10))
        let userOnly = AutoApproval.userOnly(command)
        let detail = L("AI 샌드박스 밖에서 내 계정으로 실행해요 (네트워크 켜짐, Git 인증 없음, rm은 휴지통).", "Runs as your user outside the AI's sandbox (network on, no Git credentials, rm to the Trash).")
            + "\n" + folder + "\n$ " + command + "\n\n" + L("이유: ", "Why: ") + why
            + (userOnly ? "\n" + L("직접 확인이 필요한 명령 · 자동 승인 안 함", "Needs your own check · never auto-approved") : "")
        // Switched off while the card waits: the card closes at once, and stays closed if it is switched on again.
        var switchedOff = false
        let (outcome, token, _) = card(L("샌드박스 밖 명령", "Run outside the sandbox"), detail, auto: !userOnly, allowLabel: L("실행", "Run"), context: context,
                                    stillWanted: { switchedOff = switchedOff || !Self.outsideAllowed(context.asker); return !switchedOff })
        guard !switchedOff, Self.outsideAllowed(context.asker) else { return ProjectTools.failure("Not run: " + Self.outsideOff) }
        guard outcome == .allowed || outcome == .autoAllowed else { return Self.reply(outcome, done: nil) }
        do {
            let reply = try ProjectProcess.run("/bin/zsh", ProjectProcess.guardedShellArguments(command), cwd: folder, token: token,
                                               deadline: Date().addingTimeInterval(TimeInterval(minutes) * 60), guarded: true)
            return Self.reply(outcome, done: "exit=\(reply.status)\n" + reply.output)
        } catch { return ProjectTools.failure(Self.prefix(outcome) + error.localizedDescription) }
    }

    // Claude's own permission questions (RunConditions.permission): what it would do in its sandbox and cannot without
    // the user (a network host outside the list, a command or file outside its rules) comes as the same card, with
    // "Just this once", "For this chat" and "Always in this project" (the user's choice, 2026-12-04). The last two save
    // Claude's own suggested rules (PermissionRules): the next calls get them as allowed, and the same rule asked again
    // in this answer is allowed without a card. Not counted with ask_user's 3: a working AI may ask often, so it has its
    // own limit, per Claude call (another AI or a retry in the same turn has its own). Opinion mode never edits files:
    // refused without a card. project: the chat's project; without one there is no "Always in this project".
    static let maxNative = 12
    private var nativeAsked: [String: Int] = [:]
    public func native(_ question: NativePermission, context: ToolContext, readsOnly: Bool, project: ProjectBinding? = nil) -> NativeVerdict {
        native(question, context: context, readsOnly: readsOnly, project: project, running: nil)
    }

    // The running call keeps its launch rules and its own scoped approvals even if they are revoked in the UI.
    public func nativeHandler(context: ToolContext, readsOnly: Bool, project: ProjectBinding?, allowRules: [String]) -> (NativePermission) -> NativeVerdict {
        let running = RunningRules(allowRules)
        return { self.native($0, context: context, readsOnly: readsOnly, project: project, running: running) }
    }

    private final class RunningRules {
        private let lock = NSLock()
        private var rules: Set<String>
        init(_ rules: [String]) { self.rules = Set(rules) }
        func allows(_ requested: [String], with saved: [String]) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return Set(requested).isSubset(of: rules.union(saved))
        }
        func remember(_ added: [String]) {
            lock.lock(); defer { lock.unlock() }
            rules.formUnion(added)
        }
    }

    private func native(_ question: NativePermission, context: ToolContext, readsOnly: Bool, project: ProjectBinding?, running: RunningRules?) -> NativeVerdict {
        let edits = ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(question.tool)
        guard context.origin == .member, !(readsOnly && edits) else {
            return .deny("Not allowed here: in this mode you may change only your own folders. Do not try another way; give your view or list the change for the user.")
        }
        guard Self.outsideAllowed(context.asker) else { return .deny(Self.outsideOff) }
        // Codex asks for a command to run it outside its sandbox (as the user, Git credentials and a real rm): asked each
        // time, never remembered, so a rule Claude saved for its sandbox never lets Codex skip the card. This AI's web off:
        // a host remembered for another AI is not taken, nor is one remembered here.
        let codex = context.asker?.provider == .codex
        let webOff = context.asker.map { AICapabilities.rule($0, .web) == .off } ?? false
        let network = ["SandboxNetworkAccess", "WebFetch"].contains(question.tool)
        let rules = (codex && question.tool == "Bash") || (webOff && network) ? [] : Self.rememberable(question)
        if !rules.isEmpty {
            let saved = PermissionRules.shared.rules(room: context.room, project: project, asker: context.asker)
            if running?.allows(rules, with: saved) ?? Set(rules).isSubset(of: saved) {
                running?.remember(rules)
                return .allow
            }
        }
        let key = question.call.isEmpty ? context.room.uuidString + (context.turn?.uuidString ?? "") : question.call
        lock.lock()
        let fresh = nativeAsked[key, default: 0] < Self.maxNative
        if fresh { nativeAsked[key, default: 0] += 1 }
        lock.unlock()
        guard fresh else { return .deny("This answer already asked the user \(Self.maxNative) times. Continue without it and list what is left at the end of your reply.") }
        let (title, detail, auto) = Self.describe(question, codex: codex)
        var over = false, off = false
        // No "Always in this project" when its file cannot be saved (one this version cannot read is never overwritten).
        let scopes: [ApprovalScope] = rules.isEmpty ? [] : project == nil || !PermissionRules.shared.canSave ? [.chat] : [.chat, .project]
        // Codex's allow for a host holds for the rest of its answer (acceptForSession), so the button says so.
        let once = codex && network ? L("이 답 동안", "For this answer") : L("이번 한 번", "Just this once")
        let (outcome, _, scope) = card(title, detail, auto: auto, allowLabel: once, context: context, scopes: scopes,
                                       stillWanted: { over = over || question.over(); off = off || !Self.outsideAllowed(context.asker); return !over && !off })
        // Again after the card: the switch or the answer may have changed since the card's last look, before anything is saved.
        off = off || !Self.outsideAllowed(context.asker); over = over || question.over()
        guard !off else { return .deny("Not allowed: " + Self.outsideOff) }
        guard !over else { return .deny("The answer ended before the user decided; nothing was allowed.") }
        // Saving the project's file may still fail (disk, permissions): then it is kept for this chat, and the answer's
        // log says so, rather than looking saved for good.
        if outcome == .allowed, let scope {
            let card = context.asker.map { account in
                account.name.hasPrefix(account.provider.title) ? account.name : "\(account.provider.title) (\(account.name))"
            }
            if !PermissionRules.shared.remember(rules, scope, room: context.room, project: project, card: card) {
                PermissionRules.shared.remember(rules, .chat, room: context.room, project: project, card: card)
                ProjectWork.run(for: context)?.note("Always in this project not saved; kept for this chat: " + rules.joined(separator: ", "))
            }
            running?.remember(rules)
        }
        switch outcome {
        case .allowed, .autoAllowed: return .allow
        case .refused: return .deny("The user refused. Do not do it another way (no run_outside_sandbox for it either); continue without it or tell the user what is left.")
        case .timedOut: return .deny("No answer in time; treated as refused. Do not retry now: continue without it and list it at the end of your reply for the user.")
        }
    }

    // The rules a card may remember: Claude's suggestions only when each is exactly what the card shows, so a rule never
    // allows more than the user saw: the whole command for a Bash question (never a user-only one, nor one the card shows
    // only in part), the asked host's domain for a network question (no wildcard). Files outside the folders are asked
    // each time (no backup there).
    static func rememberable(_ question: NativePermission) -> [String] {
        let shown: String
        switch question.tool {
        case "Bash":
            let whole = question.input["command"] as? String ?? ""
            guard !whole.isEmpty, !AutoApproval.userOnly(whole), whole.count <= 4000 else { return [] }
            shown = "Bash(" + whole + ")"
        case "SandboxNetworkAccess", "WebFetch":
            let host = question.input["host"] as? String ?? (question.input["url"] as? String).flatMap { URL(string: $0)?.host } ?? ""
            guard host.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*$"#, options: .regularExpression) != nil else { return [] }
            shown = "WebFetch(domain:" + host.lowercased() + ")"
        default: return []
        }
        let rules = Array(Set(question.suggestions.map { $0.hasPrefix("WebFetch(") ? "WebFetch(" + $0.dropFirst(9).lowercased() : $0 }))
        return rules == [shown] ? rules : []
    }

    // The card's words for one question, and whether the approval timer may allow it: never a user-only command, one
    // too long to show whole (the check reads all of it, the card only its start), a file outside the AI's folders (no
    // backup to undo a change, and a read may be a key or a login), or a command Codex runs outside its sandbox. codex:
    // Codex asks (its commands run as the user once allowed). The folder a command runs in and a change's diff are shown.
    static func describe(_ question: NativePermission, codex: Bool = false) -> (String, String, Bool) {
        let input = question.input
        func text(_ key: String) -> String { String((input[key] as? String ?? "").prefix(4000)) }
        let never = "\n" + L("자동 승인 안 함", "Never auto-approved")
        let said = question.summary.map { "\n\n" + L("AI 설명: ", "The AI says: ") + String($0.prefix(1000)) } ?? ""
        switch question.tool {
        case "SandboxNetworkAccess":
            return (L("네트워크 접속", "Network access"),
                    L("AI 샌드박스에서 이 주소에 접속하려고 해요: ", "The AI's sandbox wants to connect to: ") + text("host"), true)
        case "Bash":
            let whole = input["command"] as? String ?? "", command = text("command")
            let userOnly = AutoApproval.userOnly(whole), cut = command.count < whole.count
            let head = codex ? L("Codex가 샌드박스 밖에서 내 계정으로 실행하려는 명령이에요 (Git 인증 있음, rm은 휴지통이 아니라 실제 삭제).",
                                 "Codex wants to run this as your user outside its sandbox (with your Git credentials; rm deletes for real, no Trash).")
                             : L("AI 샌드박스 규칙 밖의 명령이에요.", "A command outside the AI's sandbox rules.")
            return (L("명령 실행", "Run a command"),
                    head + (text("cwd").isEmpty ? "" : "\n" + L("폴더: ", "Folder: ") + text("cwd")) + "\n$ " + command
                    + (cut ? "\n… " + L("(\(whole.count)자 중 앞부분만 보여요)", "(only the start of \(whole.count) characters)") : "")
                    + (text("description").isEmpty ? "" : "\n\n" + L("AI 설명: ", "The AI says: ") + text("description"))
                    + (userOnly ? "\n" + L("직접 확인이 필요한 명령 · 자동 승인 안 함", "Needs your own check · never auto-approved") : cut || codex ? never : ""),
                    !userOnly && !cut && !codex)
        case "Read", "Edit", "Write", "MultiEdit", "NotebookEdit", "Glob", "Grep":
            let path = [text("file_path"), text("notebook_path"), text("path"), question.blockedPath ?? ""].first { !$0.isEmpty } ?? ""
            let diff = text("diff")
            return (L("파일 접근", "File access") + " · " + question.tool, L("AI 폴더 밖의 파일이에요: ", "A file outside the AI's folders: ") + path + said
                    + (diff.isEmpty ? "" : "\n\n" + L("바뀌는 내용:", "The change:") + "\n" + diff) + never, false)
        default:
            let data = (try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys])) ?? Data()
            return (L("도구 사용", "Use a tool") + " · " + question.tool, String(String(decoding: data, as: UTF8.self).prefix(2000)) + said + never, false)
        }
    }

    // A linked folder or one inside it (symlinks resolved); default the project's root, else the chat's own folder.
    static func folder(_ asked: String?, _ context: ToolContext) -> String? {
        let roots = context.roots.filter(\.directory)
        func real(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        guard let asked, !asked.isEmpty else {
            let run = ProjectWork.get(context.projectRun)
            return run.map(\.binding.root).flatMap { $0.isEmpty ? nil : $0 } ?? (roots.first { $0.writable == true } ?? roots.first)?.path
        }
        let path = real(asked)
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue,
              roots.contains(where: { path == real($0.path) || path.hasPrefix(real($0.path) + "/") }) else { return nil }
        return path
    }

    static func prefix(_ outcome: Outcome) -> String {
        outcome == .autoAllowed ? "Allowed by the app's approval timer: the user did not answer in \(Int(AutoApproval.grace / 60)) minutes. Say so in your reply.\n" : "Allowed by the user.\n"
    }
    static func reply(_ outcome: Outcome, done: String?) -> [String: Any] {
        let text: String
        switch outcome {
        case .allowed, .autoAllowed: text = prefix(outcome) + (done ?? "Go ahead.")
        case .refused: text = "The user refused. Do not do it another way; continue without it or tell the user what is left."
        case .timedOut: text = "No answer in time; treated as refused. Do not retry now: continue without it and list it at the end of your reply for the user."
        }
        return ["content": [["type": "text", "text": text]], "isError": outcome == .refused || outcome == .timedOut]
    }
    // The chat's state lives on the main thread; a busy main thread (a test waiting on this call) gives nil after a second.
    private static func onMain<T>(_ work: @escaping () -> T?) -> T? {
        if Thread.isMainThread { return work() }
        let box = NSLock(), done = DispatchSemaphore(value: 0)
        var value: T?
        DispatchQueue.main.async { let found = work(); box.lock(); value = found; box.unlock(); done.signal() }
        guard done.wait(timeout: .now() + 1) == .success else { return nil }
        box.lock(); defer { box.unlock() }
        return value
    }
}
