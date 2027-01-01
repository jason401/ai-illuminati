import Foundation
import Darwin
import AIAccounts
import AILocalization
import AIWorkspace

// job_start, job_status and job_stop: a command longer than one answer (a COMSOL sweep of hours) runs here, owned by the
// app, after the same card as run_outside_sandbox. Measured 2026-12-04: a run_in_background task of `claude -p` dies
// with the CLI, and the user's Stop ends every process of the answer, `&` too, so the AI cannot keep one itself. The job is a small wrapper in its own session, so it outlives the answer
// and the app: it writes the output to the chat folder's jobs/<id>.log and its exit status to the app's data, where a
// restarted app finds it again. Jobs belong to one chat; the AI's Esc or Stop does not end them, job_stop does.
public final class JobLink: ToolProvider {
    public static let shared = JobLink(file: AccountStore.supportDir + "/jobs.json")
    public var active: Bool { true }
    static let maxRunning = 4   // per chat, so a stuck AI does not start sweep after sweep
    static var stopGrace: TimeInterval = 5   // after SIGTERM, then SIGKILL

    enum State: String, Codable { case running, exited, stopped, lost }
    struct Job: Codable, Equatable {
        var id: String
        var room: UUID
        var turn: UUID?
        var command: String
        var folder: String
        var log: String
        var pid: Int32           // the wrapper, also the job's process group
        var pidStart: Int64      // its start time: a PID used again after a restart is not this job
        var started: Date
        var state: State = .running
        var ended: Date?
        var exit: Int32?         // a negative value: ended by that signal
        var stopping: Bool?
        var wake: Bool?          // true: send one follow-up turn to the starter AI in this chat when it ends
        var asker: String?       // account id of the AI that started the job
    }

    private let file: String
    private let processStart: (Int32) -> Int64?
    private let signalGroup: (Int32, Int32) -> Int32
    private var doneDir: String { (file as NSString).deletingLastPathComponent + "/jobs" }
    private let lock = NSLock()
    private let saveLock = NSLock()   // one save at a time, so an older list never overwrites a newer one
    private var stopLocks: [String: NSLock] = [:]
    private var jobs: [String: Job] = [:]
    private var watchers: [String: Any] = [:]   // Process for a job started here, a DispatchSource for one found again
    private var stoppingGroups: Set<String> = []
    private var loaded = false
    private var frozen = false   // jobs.json was there but could not be read or copied aside: never saved over

    init(file: String, processStart: @escaping (Int32) -> Int64? = JobLink.startTime,
         signalGroup: @escaping (Int32, Int32) -> Int32 = { kill(-$0, $1) }) {
        self.file = file
        self.processStart = processStart
        self.signalGroup = signalGroup
    }

    public struct RunningJob: Identifiable {
        public let id: String
        public let command: String
        public let started: Date
    }

    public func running(room: UUID) -> [RunningJob] {
        resume()
        return running(room).map { RunningJob(id: $0.id, command: $0.command, started: $0.started) }
    }

    // Waits for the process group; callers on the main thread should dispatch this to a worker.
    @discardableResult public func stop(id: String, room: UUID) -> Bool {
        resume()
        return stopJob(id, room: room)?.gone == true
    }

    public func recentLog(id: String, room: UUID) -> String? {
        resume()
        guard let job = job(id, room: room) else { return nil }
        return try? Self.tail(job.log, 200).get()
    }

    public func tools() -> [[String: Any]] { [] }
    // Settings by AI's "Outside sandbox" (or Terminal) off takes away job_start only: a job already running can still be
    // checked and stopped, or switching it off would leave a wrong sweep running with nobody able to end it.
    public func tools(context: ToolContext) -> [[String: Any]] {
        guard context.origin == .member else { return [] }
        let outside = AskLink.outsideAllowed(context.asker)
        let string: [String: Any] = ["type": "string"]
        func tool(_ name: String, _ description: String, _ props: [String: Any], _ required: [String]) -> [String: Any] {
            ["name": name, "description": description, "inputSchema": ["type": "object", "properties": props, "required": required, "additionalProperties": false]]
        }
        return ([
            tool("job_start", "Start a long command (over 45 minutes, e.g. a simulation sweep or a long build) that the app runs and keeps running after your answer ends, after the same approval card as run_outside_sandbox. Same shell and limits as run_outside_sandbox. Output goes to the chat folder's jobs/<id>.log. Returns the job id at once; check it later with job_status, end it with job_stop. Set wake: true to get one follow-up turn in this chat when the job ends (with its end status and log tail) so you can continue without the user. Use this instead of your own background processes: run_in_background ends with your answer, and the user's Stop ends everything your answer started, & included.",
                 ["command": string, "why": string,
                  "folder": ["type": "string", "description": "Working folder: one of your linked folders or inside one (default: the project or chat folder)"],
                  "wake": ["type": "boolean", "description": "true: when this job ends, send one follow-up turn to you in this chat with its end status and the last lines of its log"]], ["command", "why"]),
            tool("job_status", "A job of this chat: running or its exit status, and the last lines of its log. Without id: this chat's jobs.",
                 ["id": string, "lines": ["type": "integer", "description": "Log lines from the end, 1-200, default 40"]], []),
            tool("job_stop", "Stop a running job of this chat: its whole process group (SIGTERM, then SIGKILL after 5 seconds).", ["id": string], ["id"]),
        ]).filter { outside || $0["name"] as? String != "job_start" }
    }

    public func call(_ name: String, _ arguments: [String: Any], context: ToolContext) -> [String: Any] {
        guard context.origin == .member else { return ProjectTools.failure("Not available to an AI that was asked or called to a meeting.") }
        guard name != "job_start" || AskLink.outsideAllowed(context.asker) else { return ProjectTools.failure(AskLink.outsideOff) }
        resume()
        switch name {
        case "job_start": return start(arguments, context)
        case "job_status": return status(arguments, context)
        case "job_stop": return stop(arguments, context)
        default: return ProjectTools.failure("Unknown tool: " + name)
        }
    }

    private func start(_ arguments: [String: Any], _ context: ToolContext) -> [String: Any] {
        let command = (arguments["command"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let why = (arguments["why"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let wake = arguments["wake"] as? Bool ?? false
        guard !command.isEmpty, command.count <= 4000, !command.contains("\0"), !why.isEmpty, why.count <= 1000 else { return ProjectTools.failure("Give the command (up to 4000 characters) and why it is needed.") }
        guard let folder = AskLink.folder(arguments["folder"] as? String, context) else { return ProjectTools.failure("The folder must be one of your linked folders or inside one.") }
        guard running(context.room).count < Self.maxRunning else { return ProjectTools.failure("This chat already runs \(Self.maxRunning) jobs. Wait for one or stop one with job_stop.") }
        let userOnly = AutoApproval.userOnly(command), floor = AutoApproval.floor(command)
        guard AskLink.shared.counted(context, auto: !userOnly, floor: floor) else { return ProjectTools.failure("This answer already asked \(AskLink.maxCards) times. List the command for the user at the end of your reply instead.") }
        let detail = L("앱이 AI 샌드박스 밖에서 내 계정으로 계속 실행해요. 답이 끝나도 돌고, 로그는 채팅 폴더 jobs/에 남아요 (네트워크 켜짐, Git 인증 없음, rm은 휴지통).",
                       "The app keeps it running as your user outside the AI's sandbox, also after the answer; the log goes to the chat folder's jobs/ (network on, no Git credentials, rm to the Trash).")
            + (wake ? "\n" + L("끝나면 이 채팅에서 AI가 이어서 진행해요.", "When it ends, the AI gets one follow-up turn in this chat to continue.") : "")
            + "\n" + folder + "\n$ " + command + "\n\n" + L("이유: ", "Why: ") + why
            + (userOnly ? "\n" + AutoApproval.note(auto: false, floor: floor) : "")
        var switchedOff = false
        let (outcome, _, _) = AskLink.shared.card(L("오래 걸리는 작업 시작", "Start a long job"), detail, auto: !userOnly, floor: floor, allowLabel: L("시작", "Start"), context: context,
                                                stillWanted: { switchedOff = switchedOff || !AskLink.outsideAllowed(context.asker); return !switchedOff })
        guard !switchedOff, AskLink.outsideAllowed(context.asker) else { return ProjectTools.failure("Not started: " + AskLink.outsideOff) }
        guard outcome == .allowed || outcome == .autoAllowed else { return AskLink.reply(outcome, done: nil) }
        do {
            let job = try launch(command, folder: folder, context: context, wake: wake)
            ProjectWork.run(for: context)?.note("job_start " + job.id + " → " + String(command.prefix(80)))
            let after = wake ? "you will get one follow-up turn in this chat when it ends." : "the user is told in this chat when it ends."
            return AskLink.reply(outcome, done: "Started job \(job.id). It keeps running after your answer; \(after)\nLog: \(job.log)\nCheck it with job_status, end it with job_stop.")
        } catch { return ProjectTools.failure(AskLink.prefix(outcome) + error.localizedDescription) }
    }

    // The wrapper: its output is the log (opened by the app); its own process group (Process makes one, so setsid only without it), which the answer's group kill and
    // the app's quit leave alone; the command in that group, SIGTERM ignored by the wrapper only, so job_stop's SIGTERM to
    // the group reaches the command and the wrapper still writes the status. Leftovers of the group get SIGTERM at the end.
    static let wrapper = """
        import os, signal, sys
        done = sys.argv[1]
        if os.getpgrp() != os.getpid(): os.setsid()
        signal.signal(signal.SIGTERM, signal.SIG_IGN); signal.signal(signal.SIGHUP, signal.SIG_IGN); signal.signal(signal.SIGINT, signal.SIG_IGN)
        child = os.fork()
        if child == 0:
            for s in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT): signal.signal(s, signal.SIG_DFL)
            null = os.open(os.devnull, os.O_RDONLY)
            os.dup2(null, 0); os.dup2(1, 2)
            os.closerange(3, 256)
            os.execvp(sys.argv[2], sys.argv[2:])
        status = os.waitpid(child, 0)[1]
        code = -os.WTERMSIG(status) if os.WIFSIGNALED(status) else os.WEXITSTATUS(status)
        with open(done + ".tmp", "w") as f: f.write(str(code))
        os.rename(done + ".tmp", done)
        try: os.killpg(0, signal.SIGTERM)
        except OSError: pass
        """

    private func launch(_ command: String, folder: String, context: ToolContext, wake: Bool = false) throws -> Job {
        let id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
        let logs = Self.logFolder(context.room)
        try FileManager.default.createDirectory(atPath: logs, withIntermediateDirectories: true)
        // The chat folder is the AI's: a jobs/ swapped for a link would put the log (and job_status's reads) elsewhere.
        // Opened once and the log made inside that folder, so a swap after the check changes nothing.
        let dir = Self.openFolder(logs)
        guard dir >= 0 else { throw ProjectError.make("The chat folder's jobs/ is not a plain folder (a link?), so no job was started.") }
        defer { close(dir) }
        try FileManager.default.createDirectory(atPath: doneDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let log = logs + "/\(id).log"
        let fd = openat(dir, "\(id).log", O_WRONLY | O_APPEND | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw ProjectError.make("Could not write the job's log in the chat folder.") }
        let out = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let header = "$ \(command)\n# \(folder) · \(ISO8601DateFormatter().string(from: Date()))\n"
        try? out.write(contentsOf: Data(header.utf8))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", "-c", Self.wrapper, doneDir + "/\(id).exit", "/bin/zsh"] + FullAutoGuard.guardedLoginArguments(command)
        p.currentDirectoryURL = URL(fileURLWithPath: folder)
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"; environment["GIT_SSH_COMMAND"] = "/usr/bin/ssh -o BatchMode=yes"
        environment.removeValue(forKey: "AI_ILLUMINATI_PROJECT_PROCESS")
        p.environment = FullAutoGuard.environment(environment)
        p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] _ in self?.ended(id) }
        // Locked from the start to the job's entry: a command that ends at once waits in ended() until it is there.
        lock.lock()
        // Counted again after the card, under the lock: two cards allowed together would each have seen room for one.
        guard jobs.values.filter({ $0.room == context.room && $0.state == .running }).count < Self.maxRunning else {
            lock.unlock(); unlinkat(dir, "\(id).log", 0)
            throw ProjectError.make("This chat already runs \(Self.maxRunning) jobs. Wait for one or stop one with job_stop.")
        }
        do { try p.run() } catch { lock.unlock(); throw ProjectError.make("Could not start the job.") }
        let job = Job(id: id, room: context.room, turn: context.turn, command: command, folder: folder, log: log,
                      pid: p.processIdentifier, pidStart: processStart(p.processIdentifier) ?? 0, started: Date(),
                      wake: wake ? true : nil, asker: context.asker?.id)
        jobs[id] = job; watchers[id] = p
        lock.unlock()
        // A job missing from jobs.json could not be found or stopped after a restart: then it does not run at all.
        guard save() else {
            lock.lock(); jobs[id] = nil; watchers[id] = nil; lock.unlock()
            // The wrapper may not have made its own group yet (setsid): the wrapper itself too.
            kill(-job.pid, SIGKILL); kill(job.pid, SIGKILL)
            throw ProjectError.make("Could not record the job in the app's data, so it was stopped.")
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .projectJobStarted, object: nil, userInfo: ["room": job.room])
        }
        return job
    }

    private func status(_ arguments: [String: Any], _ context: ToolContext) -> [String: Any] {
        guard let id = arguments["id"] as? String, !id.isEmpty else {
            let mine = list(context.room)
            let text = mine.isEmpty ? "This chat has no jobs." : mine.suffix(10).map { Self.line($0) }.joined(separator: "\n")
            return ["content": [["type": "text", "text": text]]]
        }
        guard let job = job(id, room: context.room) else { return ProjectTools.failure("No job \(id) in this chat.") }
        let lines = max(1, min(200, arguments["lines"] as? Int ?? 40))
        let log: String
        switch Self.tail(job.log, lines) {
        case .success(let text): log = text
        case .failure(let error): log = error.rawValue
        }
        return ["content": [["type": "text", "text": Self.line(job) + "\nLog: \(job.log)\n--- last \(lines) lines ---\n" + log]]]
    }

    private func stop(_ arguments: [String: Any], _ context: ToolContext) -> [String: Any] {
        guard let id = arguments["id"] as? String, let result = stopJob(id, room: context.room) else { return ProjectTools.failure("No job \(arguments["id"] as? String ?? "") in this chat.") }
        guard result.wasRunning else { return ["content": [["type": "text", "text": "Already ended. " + Self.line(result.job)]]] }
        ProjectWork.run(for: context)?.note("job_stop " + id)
        guard result.gone else {
            return ProjectTools.failure("Could not stop process group \(result.job.pid). " + Self.line(result.job))
        }
        return ["content": [["type": "text", "text": "Stopped. " + Self.line(result.job)]]]
    }

    private func stopJob(_ id: String, room: UUID) -> (job: Job, wasRunning: Bool, gone: Bool)? {
        lock.lock()
        guard let initial = jobs[id], initial.room == room else { lock.unlock(); return nil }
        guard initial.state == .running else { lock.unlock(); return (initial, false, true) }
        let stopLock = stopLocks[id] ?? NSLock()
        stopLocks[id] = stopLock
        lock.unlock()

        stopLock.lock()
        defer { stopLock.unlock() }
        lock.lock()
        guard let job = jobs[id] else { lock.unlock(); return nil }
        guard job.state == .running else { lock.unlock(); return (job, false, true) }
        let group = job.pid
        guard group > 1 else { lock.unlock(); return (job, true, false) }
        let owner = watchers[id] as? Process
        func finished() -> (Job, Bool, Bool) {
            ended(id, afterStop: true)
            return (self.job(id, room: room) ?? job, true, true)
        }
        if groupGone(job, owner: owner) {
            lock.unlock()
            return finished()
        }

        // Only a Process launched here can vouch for a job whose start time could not be read at launch.
        let sameLeader = job.pidStart == 0
            ? owner?.isRunning == true && getpgid(group) == group
            : processStart(group) == job.pidStart
        guard stoppingGroups.contains(id) || sameLeader else { lock.unlock(); return (job, true, false) }
        jobs[id]?.stopping = true
        let firstStop = stoppingGroups.insert(id).inserted
        lock.unlock()
        save()

        // Recheck after saving and before escalation, since the process group can exit in either interval.
        guard !groupGone(job, owner: owner) else { return finished() }
        _ = signalGroup(group, SIGTERM)
        if !waitForGroup(job, owner: owner, seconds: Self.stopGrace) && !groupGone(job, owner: owner) {
            _ = signalGroup(group, SIGKILL)
            guard waitForGroup(job, owner: owner, seconds: 2) else {
                if firstStop { watchStoppedGroup(job, owner: owner) }
                return (job, true, false)
            }
        }
        return finished()
    }

    private func groupGone(_ job: Job, owner: Process?) -> Bool {
        if let start = processStart(job.pid) {
            if job.pidStart != 0 { return start != job.pidStart }
            if let owner, !owner.isRunning { return true }
        }
        return signalGroup(job.pid, 0) != 0 && errno == ESRCH
    }

    private func waitForGroup(_ job: Job, owner: Process?, seconds: TimeInterval) -> Bool {
        let until = ProcessInfo.processInfo.systemUptime + seconds
        while !groupGone(job, owner: owner) {
            if ProcessInfo.processInfo.systemUptime >= until { return false }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return true
    }

    // The wrapper's one exit event may already have fired while we were waiting for the rest of its group.
    private func watchStoppedGroup(_ job: Job, owner: Process?) {
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, lock.withLock({ self.stoppingGroups.contains(job.id) }) else { return }
            if groupGone(job, owner: owner) { ended(job.id, afterStop: true) }
            else { watchStoppedGroup(job, owner: owner) }
        }
    }

    // At app start (and before each call): jobs of an earlier run of the app are found again by PID and its start time;
    // one that ended meanwhile reads its status; one gone without a status (the Mac restarted, the wrapper was killed) is
    // marked lost. Each still running is watched until it ends.
    public func resume() {
        lock.lock()
        guard !loaded else { lock.unlock(); return }
        loaded = true
        var info = stat()
        let there = lstat(file, &info) == 0
        let data = try? Data(contentsOf: URL(fileURLWithPath: file))
        let decoded = data.flatMap { try? JSONDecoder().decode([Job].self, from: $0) }
        // A list this version cannot read is kept beside it before the next save replaces it: its jobs may still run.
        // One that cannot be read at all, or not copied, is never saved over (job_start then refuses: unrecorded).
        if there && data == nil { frozen = true }
        else if let data, decoded == nil {
            frozen = (try? data.write(to: URL(fileURLWithPath: file + ".unreadable-\(Int(Date().timeIntervalSince1970))"), options: .atomic)) == nil
        }
        if frozen { NSLog("AI Illuminati: jobs.json could not be read or copied aside; it is not saved over") }
        else if data != nil && decoded == nil { NSLog("AI Illuminati: jobs.json could not be read; kept a copy beside it") }
        let saved = decoded ?? []
        for job in saved where jobs[job.id] == nil { jobs[job.id] = job }
        let open = jobs.values.filter { $0.state == .running && watchers[$0.id] == nil }
        lock.unlock()
        for job in open {
            if job.pidStart != 0, processStart(job.pid) == job.pidStart {
                let source = DispatchSource.makeProcessSource(identifier: job.pid, eventMask: .exit, queue: .global())
                source.setEventHandler { [weak self] in self?.ended(job.id) }
                lock.withLock {
                    if jobs[job.id]?.state == .running { watchers[job.id] = source }
                    else { source.cancel() }
                }
                source.resume()
                // Ended before the source watched it.
                if processStart(job.pid) != job.pidStart { ended(job.id) }
            } else { ended(job.id, restarted: true) }
        }
        save()
    }

    // The wrapper ended: its written status, else stopped (job_stop's SIGKILL) or lost.
    private func ended(_ id: String, restarted: Bool = false, afterStop: Bool = false) {
        lock.lock()
        guard var job = jobs[id], job.state == .running else { lock.unlock(); return }
        if afterStop { stoppingGroups.remove(id) }
        guard !stoppingGroups.contains(id) else { lock.unlock(); return }
        stopLocks[id] = nil
        (watchers.removeValue(forKey: id) as? DispatchSourceProcess)?.cancel()
        let code = (try? String(contentsOfFile: doneDir + "/\(id).exit", encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        job.exit = code
        job.state = job.stopping == true ? .stopped : code != nil ? .exited : restarted ? .lost : .stopped
        job.ended = Date()
        jobs[id] = job
        lock.unlock()
        save()
        try? FileManager.default.removeItem(atPath: doneDir + "/\(id).exit")
        let notice = Self.notice(job)
        var info: [String: Any] = ["id": job.id, "room": job.room, "line": notice, "ok": job.state == .exited && job.exit == 0,
                                   "failed": job.state == .exited && job.exit != 0 || job.state == .lost]
        if let turn = job.turn { info["turn"] = turn }
        if job.wake == true {
            info["wake"] = true
            info["status"] = Self.line(job)
            info["logPath"] = job.log
            if let asker = job.asker { info["asker"] = asker }
            switch Self.tail(job.log, 40) {
            case .success(let text): info["log"] = text
            case .failure(let error): info["log"] = error.rawValue
            }
        }
        DispatchQueue.main.async { NotificationCenter.default.post(name: .projectJobEnded, object: nil, userInfo: info) }
    }

    @discardableResult private func save() -> Bool {
        saveLock.lock(); defer { saveLock.unlock() }
        lock.lock()
        let all = jobs.values.sorted { $0.started < $1.started }, held = frozen
        lock.unlock()
        guard !held else { return false }
        // The newest 200 are kept; older ended ones go (their logs stay in the chat folders).
        let kept = all.filter { $0.state == .running } + all.filter { $0.state != .running }.suffix(200)
        guard let data = try? JSONEncoder().encode(kept.sorted { $0.started < $1.started }) else { return false }
        try? FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        return (try? data.write(to: URL(fileURLWithPath: file), options: .atomic)) != nil
    }

    private func job(_ id: String, room: UUID) -> Job? { lock.lock(); defer { lock.unlock() }; return jobs[id].flatMap { $0.room == room ? $0 : nil } }
    func working(in root: String) -> Bool {
        resume()
        lock.lock(); defer { lock.unlock() }
        return jobs.values.contains { $0.state == .running && ($0.folder == root || $0.folder.hasPrefix(root + "/")) }
    }

    private func list(_ room: UUID) -> [Job] { lock.lock(); defer { lock.unlock() }; return jobs.values.filter { $0.room == room }.sorted { $0.started < $1.started } }
    private func running(_ room: UUID) -> [Job] { list(room).filter { $0.state == .running } }

    static func logFolder(_ room: UUID) -> String { AccountStore.supportDir + "/chats/\(room.uuidString).work/files/jobs" }

    static func line(_ job: Job) -> String {
        let took = Int((job.ended ?? Date()).timeIntervalSince(job.started))
        let time = took >= 3600 ? "\(took / 3600)h \(took % 3600 / 60)m" : took >= 60 ? "\(took / 60)m \(took % 60)s" : "\(took)s"
        let state: String
        switch job.state {
        case .running: state = "running"
        case .exited: state = (job.exit ?? 0) < 0 ? "ended by signal \(-(job.exit ?? 0))" : "exited with status \(job.exit ?? 0)"
        case .stopped: state = "stopped by job_stop" + (job.exit.map { $0 < 0 ? " (signal \(-$0))" : " (status \($0))" } ?? "")
        case .lost: state = "lost: the app restarted and the job was no longer there (Mac restart or killed); its status is unknown"
        }
        return "\(job.id) · \(state) · \(time) · $ " + String(job.command.prefix(120))
    }

    // The chat's one line when a job ends.
    static func notice(_ job: Job) -> String {
        let command = String(job.command.prefix(60)) + (job.command.count > 60 ? "…" : "")
        switch job.state {
        case .exited where job.exit == 0: return L("작업 \(job.id) 끝남 · ", "Job \(job.id) done · ") + command
        case .exited: return L("작업 \(job.id) 실패 (종료 코드 \(job.exit ?? 0)) · ", "Job \(job.id) failed (exit \(job.exit ?? 0)) · ") + command
        case .stopped: return L("작업 \(job.id) 멈춤 · ", "Job \(job.id) stopped · ") + command
        case .lost, .running: return L("작업 \(job.id) 앱 재시작으로 연결 끊김 · ", "Job \(job.id) lost when the app restarted · ") + command
        }
    }

    // The chat folder is the AI's to change: a log swapped for a link (or a hard link, a pipe) is not read, or job_status
    // would hand the AI any file the app can read.
    private enum LogError: String, Error {
        case folder = "(no log: jobs/ is not a plain folder)"
        case missing = "(no log)"
        case invalid = "(no log: not a plain file)"
    }

    private static func tail(_ path: String, _ lines: Int) -> Result<String, LogError> {
        let dir = openFolder((path as NSString).deletingLastPathComponent)
        guard dir >= 0 else { return .failure(.folder) }
        let fd = openat(dir, (path as NSString).lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        close(dir)
        guard fd >= 0 else { return .failure(.missing) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { close(fd); return .failure(.invalid) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            let size = try handle.seekToEnd()
            let limit: UInt64 = 64_000
            try handle.seek(toOffset: size > limit ? size - limit : 0)
            let text = String(decoding: try handle.read(upToCount: Int(limit)) ?? Data(), as: UTF8.self)
            let count = text.hasSuffix("\n") ? lines + 1 : lines
            return .success(text.split(separator: "\n", omittingEmptySubsequences: false).suffix(count).joined(separator: "\n"))
        } catch { return .failure(.missing) }
    }

    // A folder itself, not a link to one (O_NOFOLLOW checks only the log's own name), opened: the log is then made or
    // read relative to it, never by its path again. -1 when it is a link or no folder.
    static func openFolder(_ path: String) -> Int32 { open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }

    // A process's start time in microseconds (sysctl), nil when there is no such process.
    static func startTime(_ pid: Int32) -> Int64? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid, info.kp_proc.p_stat != SZOMB else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Int64(start.tv_sec) * 1_000_000 + Int64(start.tv_usec)
    }
}

extension Notification.Name {
    // A new job has been recorded and can be shown in its room's chip.
    public static let projectJobStarted = Notification.Name("AIIlluminatiProjectJobStarted")
    // A job (job_start) ended: room, turn, line. The chat adds the line to that turn; ApprovalAlerts shows a notification.
    public static let projectJobEnded = Notification.Name("AIIlluminatiProjectJobEnded")
}
