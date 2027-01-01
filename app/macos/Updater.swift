import Cocoa
import Darwin
import ServiceManagement
import AIAccounts
import AIChat
import AILocalization
import AIRuntime

// stable is a deployment channel; main is the beta channel, where changes arrive first.
// Only the app-owned checkout is ever changed.
// Each Mac builds with its existing local identity; developer repositories are never touched.
final class Updater: ObservableObject {
    // Only checks run on their own; installing a new version always waits for the button.
    // The key keeps its old name so an existing on/off choice carries over.
    @Published var enabled: Bool {
        didSet { UserDefaults.app.set(enabled, forKey: "autoUpdate") }
    }
    @Published private(set) var checking = false
    @Published private(set) var status = ""
    @Published private(set) var available: String?
    /// The branch updates come from: "stable" (default) or "main" (beta).
    @Published private(set) var channel = UpdateChannel.current
    var isBusy: () -> Bool = { false }
    /// How many chats and imports are running, for the phone page's "replaced after n tasks" (isBusy is whether any is).
    var activeWork: () -> Int = { 0 }
    /// What that work is, for the wait line: "Agent 2 · 폴더 준비 1 · 결과 처리 대기 1" (held).
    var busyReason: () -> String = { "" }
    /// After an update started from the phone page: calls back true once that page answers again here
    /// (PhoneServer.reachable). Until then the new app does not acknowledge, so the installer brings the old one back.
    var phoneReady: (@escaping (Bool) -> Void) -> Void = { $0(false) }
    var onAvailableChange: () -> Void = {}

    static let every: TimeInterval = 3 * 3600, retry: TimeInterval = 10, first: TimeInterval = 60

    /// Running rooms that hold the app swap back. The app's own hidden meetings (memory cleanup, skill review) point
    /// to themselves, start by themselves every few minutes, show nowhere and are tried again later, so they do not.
    static func blockingWork(_ running: Set<UUID>, meetingOf: (UUID) -> UUID?) -> Int {
        running.filter { meetingOf($0) != $0 }.count
    }
    /// Everything that holds the swap back and what it is. `chats` is blockingWork; blank-room orders count over their whole
    /// life (ProjectActivity), also between chats: a folder being made, orders waiting, the coordinator's wake and unread results.
    /// Agents are seat chats, so they are in `chats` too and count once. `other`: imports, pushes, saves.
    static func held(chats: Int, activity: ProjectActivity, other: Int = 0) -> (count: Int, reason: String) {
        let answering = max(0, chats - activity.agents)
        let parts = [answering > 0 ? L("채팅 \(answering)", "Chats \(answering)") : "", activity.summary, other > 0 ? L("기타 작업 \(other)", "Other work \(other)") : ""]
        return (answering + activity.total + other, parts.filter { !$0.isEmpty }.joined(separator: " · "))
    }
    static let repository = "https://github.com/jason401/ai-illuminati.git"
    let root = URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("source")
    /// True while the installer helper prepares the swap; channel and Update Now wait for it.
    @Published private(set) var installing = false
    /// What Update Now is doing, for the bar in Settings and the line in the menu; nil when idle.
    @Published private(set) var progress: UpdateProgress?
    private var revision: String { Bundle.main.object(forInfoDictionaryKey: "AISourceRevision") as? String ?? "" }
    private var updates: URL { URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("updates") }
    private var target: URL {
        // The user may explicitly choose the per-user Applications folder.
        let personal = UserDefaults.app.bool(forKey: "installInUserApplications")
        let base = personal ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications") : URL(fileURLWithPath: "/Applications")
        return base.appendingPathComponent("AI Illuminati.app")
    }
    private var migrating: Bool { Bundle.main.bundleURL.standardizedFileURL != target.standardizedFileURL }
    private var staged: URL { root.appendingPathComponent("AI Illuminati.update.app") }
    private let work = DispatchQueue(label: "updater")
    private var timer: Timer?
    private var waitingChannel: String?
    private var waitTask: DispatchWorkItem?
    /// The install in progress was started from the phone page (kept while it waits for idle).
    private var remoteInstall = false
    /// The last state reported, saved or not (the phone page reads "testing", "building"… from it).
    private var reported: [String: String] = [:]
    private var stateFile: URL { URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("update.json") }

    init() {
        enabled = UserDefaults.app.object(forKey: "autoUpdate") as? Bool ?? true
        let state = loadState()
        reported = state
        status = Self.describe(state)
        let pending = state["status"] == "companion" && state["lastCompanion"] != "foreign"
        if let next = state["next"], pending || (state["status"] == "available" && next != revision) {
            available = next
        }
    }

    func start() {
        acknowledgeInstallation()
        // A developer build is moved to its install location once, without waiting for the button.
        if migrating { return schedule(after: 2) { $0.install() } }
        schedule(after: Self.first) { if $0.enabled { $0.check() } }
        timer = Timer.scheduledTimer(withTimeInterval: Self.every, repeats: true) { [weak self] _ in
            guard let self, self.enabled else { return }
            self.check()
        }
    }

    private func schedule(after seconds: TimeInterval, _ step: @escaping (Updater) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if let self { step(self) }
        }
    }

    /// Switches between Stable and Beta, then looks right away. What the other channel found no longer applies.
    func setChannel(_ name: String) {
        guard UpdateChannel.all.contains(name), name != channel else { return }
        cancelWaiting()
        progress = nil
        channel = name
        UserDefaults.app.set(name, forKey: UpdateChannel.key)
        setAvailable(nil)
        report(["status": ""])
        if !checking && !installing { check() }   // a running check looks again when it ends
    }

    /// True while `branch` is still the chosen channel (asked from the update queue).
    private func still(_ branch: String) -> Bool { DispatchQueue.main.sync { channel == branch } }

    /// Checks for a new version and can finish an already requested companion swap.
    func check() {
        guard !checking, !installing, waitingChannel == nil else { return }
        checking = true
        progress = nil
        let branch = channel
        report(["status": "checking"], save: false)
        work.async {
            defer { DispatchQueue.main.async { self.finished(branch) } }
            do {
                try self.withSource(branch) { step, companion in
                    // The channel changed while this ran: its result belongs to the other channel.
                    guard self.still(branch) else { return }
                    var state = ["status": companion ? "companion" : "available", "current": self.revision, "next": step.new]
                    if companion && self.loadState()["lastCompanionRevision"] != step.new {
                        state["lastCompanion"] = ""
                    }
                    self.report(state)
                    self.setAvailable(step.new)
                }
            } catch {
                if self.still(branch) { self.report(["status": "failed", "current": self.revision, "detail": String(describing: error)]) }
            }
        }
    }

    /// Ends a check or install; if the channel changed meanwhile, looks again (without installing).
    private func finished(_ branch: String) {
        checking = false
        if channel != branch { check() }
    }

    /// Runs only after the user asks: tests, builds and installs the chosen channel's version.
    /// `remote`: asked from the phone page; the new app then acknowledges only once that page answers again.
    func install(remote: Bool = false) {
        guard !checking, !installing else { return }
        remoteInstall = remote
        let branch = channel
        cancelWaiting()
        progress = UpdateProgress(estimates: UpdateProgress.saved)
        // Fetch, test and build alongside ongoing chats; only the final app swap waits for idle.
        checking = true
        report(["status": "checking"], save: false)
        work.async {
            defer { DispatchQueue.main.async { self.settle(); self.finished(branch) } }
            if self.migrating { return self.handoff(staged: Bundle.main.bundleURL, next: self.revision) }
            do {
                try self.withSource(branch) { step, companion in
                    if companion {
                        try step.advance(self.gitStep)
                        self.update { $0.move(to: 2) }
                        do {
                            _ = try self.companion("prepare")
                            guard self.still(branch) else { return }
                            let result = try self.companion("apply")
                            self.companionResult(result, step: step)
                        } catch {
                            if self.still(branch) { self.companionResult("failed", step: step) }
                        }
                        return
                    }
                    // A build made earlier for this version (e.g. while waiting for a chat) is reused.
                    let ready = (try? self.git("rev-parse", "HEAD")) == step.new && !step.switching
                        && (NSDictionary(contentsOf: self.staged.appendingPathComponent("Contents/Info.plist"))?["AISourceRevision"] as? String) == step.new
                    if !ready {
                        do {
                            try step.advance(self.gitStep)
                            self.report(["status": "testing", "current": self.revision, "next": step.new], save: false)
                            self.update { $0.move(to: 1) }
                            // The short update check (main passed the full test before its push); a version
                            // without it (older stable) still runs the full test.
                            let quick = FileManager.default.fileExists(atPath: self.root.appendingPathComponent("tools/tests/update_check.sh").path)
                            try self.shell(["zsh", quick ? "tools/tests/update_check.sh" : "tools/tests/run_mode2.sh"], timeout: (quick ? 15 : 30) * 60, step: "tests")
                            self.report(["status": "building", "current": self.revision, "next": step.new], save: false)
                            self.update { $0.move(to: 2) }
                            try self.shell(["zsh", "tools/build_app.sh", "--stage"], timeout: 20 * 60, step: "build")
                        } catch {
                            // Only this private, clean checkout can be reset; never a developer folder.
                            step.restore(self.gitStep)
                            throw error
                        }
                    }
                    // Testing and building take minutes: a channel picked meanwhile waits for a new Update Now.
                    guard self.still(branch) else { return }
                    self.handoff(staged: self.staged, next: step.new, channel: branch)
                }
            } catch {
                self.update { $0.failed = true }
                if self.still(branch) { self.reportFailedInstall(String(describing: error), remote: remote) }
            }
        }
    }

    /// Changes the progress on the main thread (the bar is drawn from it).
    private func update(_ change: @escaping (inout UpdateProgress) -> Void) {
        if Thread.isMainThread { if progress != nil { change(&progress!) } }
        else { DispatchQueue.main.async { self.update(change) } }
    }

    /// An install that ended without handing off, failing or waiting (up to date, channel changed…) hides the bar.
    private func settle() {
        if let current = progress, !current.failed, !current.waiting, !installing { progress = nil }
    }

    private func setAvailable(_ next: String?) {
        DispatchQueue.main.async {
            guard self.available != next else { return }
            self.available = next
            self.onAvailableChange()
        }
    }

    // MARK: Steps

    private func companion(_ action: String, compare: String? = nil) throws -> String {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/companion.py")
        return try execute(["/usr/bin/python3", "-IB", helper.path, action, root.path, target.path] + (compare.map { [$0] } ?? []),
                           timeout: action == "prepare" ? 540 : 30, step: action, live: action == "prepare")
    }

    static func companionStatus(_ output: String) -> String {
        ["installed", "current", "absent", "running", "foreign"].contains(output) ? output : "failed"
    }

    static func mayFinishCompanion(_ saved: [String: String], revision: String) -> Bool {
        saved["lastCompanion"] == "running" && saved["lastCompanionRevision"] == revision
    }

    private func companionResult(_ output: String, step: ChannelStep) {
        let result = Self.companionStatus(output)
        let pending = result == "failed" || result == "running"
        setAvailable(pending ? step.new : nil)
        report(["status": pending || result == "foreign" ? "companion" : "current", "current": revision,
                "next": step.new, "lastCompanion": result, "lastCompanionRevision": step.new])
    }

    /// The second argument is true when the installed main binary needs no replacement.
    private func withSource(_ branch: String, _ body: (ChannelStep, Bool) throws -> Void) throws {
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lockPath = root.deletingLastPathComponent().appendingPathComponent("source.lock").path
        let lockFD = open(lockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard lockFD >= 0 else { throw Failure(description: "Cannot open update lock") }
        defer { close(lockFD) }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { return report(["status": "postponed"]) }
        defer { flock(lockFD, LOCK_UN) }
        guard root.resolvingSymlinksInPath().path == root.path else {
            throw Failure(description: "Update source must not be a symbolic link")
        }
        if !FileManager.default.fileExists(atPath: root.path) {
            let temporary = root.deletingLastPathComponent().appendingPathComponent("source-clone-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temporary) }
            _ = try execute(["/usr/bin/git", "clone", "--branch", branch, "--single-branch", Self.repository, temporary.path],
                        timeout: 180, step: "clone", directory: root.deletingLastPathComponent())
            try FileManager.default.moveItem(at: temporary, to: root)
        }
        guard try git("remote", "get-url", "origin") == Self.repository else {
            throw Failure(description: "Unexpected update repository")
        }
        guard try git("status", "--porcelain", "--untracked-files=normal").isEmpty else {
            return report(["status": "local-changes"])
        }
        let step = try ChannelStep.look(branch: branch, revision: revision, git: gitStep)
        switch step.outcome {
        case .newer, .current:
            guard step.mainUnchanged(revision: revision, git: gitStep) else { return try body(step, false) }
            // The installed helper compares inputs without executing checkout code.
            let checkedOut = try git("rev-parse", "HEAD") == step.new
            if !checkedOut && step.outcome == .current &&
                (try? git("merge-base", "--is-ancestor", step.old, step.new)) == nil {
                setAvailable(nil)
                report(["status": "current", "current": revision])
                return
            }
            let result = try companion("check", compare: checkedOut ? nil : step.new)
            guard still(branch) else { return }
            if result != "pending" {
                companionResult(result, step: step)
            } else if checkedOut && Self.mayFinishCompanion(loadState(), revision: step.new) {
                // Retry only the already approved revision, with no build or launch.
                // Missing or stale candidates return to the normal Update Now flow.
                if let applied = try? companion("apply") {
                    companionResult(applied, step: step)
                } else {
                    report(["status": "companion", "current": revision, "next": step.new,
                            "lastCompanion": "failed"])
                    try body(step, true)
                }
            } else {
                try body(step, true)
            }
        case .localCommits: report(["status": "local-commits"])
        case .otherBranch: report(["status": "other-branch", "detail": step.head])
        case .localBuild:
            setAvailable(nil)
            report(["status": "local-build", "current": revision])
        case .ahead:
            setAvailable(nil)
            report(["status": "ahead", "current": revision, "channel": branch])
        }
    }

    /// `channel` is the update channel this install came from; nil for moving a development build.
    private func handoff(staged: URL, next: String, channel: String? = nil) {
        DispatchQueue.main.sync {
            update { $0.move(to: 3) }
            guard !isBusy() else {
                waitForIdle(channel ?? self.channel)
                return
            }
            do {
                // Avoid migrating a second app while a legacy copy is still running.
                let others = NSRunningApplication.runningApplications(withBundleIdentifier: "local.aiilluminati")
                    .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
                guard others.isEmpty else { throw Failure(description: L("다른 AI Illuminati 앱을 먼저 종료해 주세요", "Quit the other AI Illuminati copy first")) }
                try FileManager.default.createDirectory(at: updates, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let token = UUID().uuidString
                let helper = staged.appendingPathComponent("Contents/Resources/install_app.py")
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                var args = [helper.path, "--staged", staged.path, "--current", Bundle.main.bundleURL.path,
                            "--target", target.path, "--support", AccountStore.supportDir,
                            "--pid", String(ProcessInfo.processInfo.processIdentifier), "--token", token]
                if SMAppService.mainApp.status == .enabled { args.append("--restore-login") }
                if remoteInstall { args.append("--remote") }
                process.arguments = args
                process.currentDirectoryURL = URL(fileURLWithPath: "/")
                process.environment = cleanEnvironment()
                process.standardInput = FileHandle.nullDevice
                let log = updates.appendingPathComponent("install.log")
                if !FileManager.default.fileExists(atPath: log.path) { FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
                let output = try FileHandle(forWritingTo: log)
                try output.seekToEnd()
                process.standardOutput = output
                process.standardError = output
                try process.run()
                installing = true
                waitForInstaller(process, token: token, next: next, channel: channel, deadline: Date().addingTimeInterval(120))
            } catch {
                update { $0.failed = true }
                reportFailedInstall(String(describing: error), remote: remoteInstall)
            }
        }
    }

    private func waitForInstaller(_ process: Process, token: String, next: String, channel: String?, deadline: Date) {
        // Poll without blocking the UI. Recheck busy immediately before graceful termination.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            let ready = self.updates.appendingPathComponent(token + ".ready")
            if FileManager.default.fileExists(atPath: ready.path) {
                // The last moment before the swap: a channel picked meanwhile cancels this install.
                guard UpdateChannel.proceeds(started: channel, now: self.channel) else {
                    process.terminate()
                    self.installing = false
                    self.report(["status": "channel-changed", "current": self.revision])
                    self.check()
                    return
                }
                guard !self.isBusy() else {
                    process.terminate()
                    self.installing = false
                    self.waitForIdle(channel ?? self.channel)
                    return
                }
                if SMAppService.mainApp.status == .enabled {
                    do { try SMAppService.mainApp.unregister() }
                    catch {
                        process.terminate()
                        self.installing = false
                        self.update { $0.failed = true }
                        self.report(["status": "failed", "detail": "Could not unregister old login item: \(error)"])
                        return
                    }
                }
                self.update { $0.move(to: 4) }
                if let done = self.progress { UpdateProgress.remember(done) }   // the next update estimates the time left from these
                NSApp.terminate(nil)
            } else if !process.isRunning || Date() > deadline {
                if process.isRunning { process.terminate() }
                self.installing = false
                self.update { $0.failed = true }
                self.reportFailedInstall(L("설치 준비 실패: updates/install.log를 확인해 주세요", "Installer preparation failed; see updates/install.log"), remote: self.remoteInstall)
            } else { self.waitForInstaller(process, token: token, next: next, channel: channel, deadline: deadline) }
        }
    }

    /// Called on the main queue after chat, import or game state changes, and every ten seconds.
    func resumeWhenIdle() {
        guard let branch = waitingChannel else { return }
        guard branch == channel else { cancelWaiting(); return }
        guard !checking, !installing else { return }
        if isBusy() { waitForIdle(branch); return }
        cancelWaiting()
        report(["status": "resuming"], save: false)
        install(remote: remoteInstall)
        update { $0.show(L("작업 완료 확인 · 준비된 업데이트를 적용해요", "Work finished · applying prepared update")) }
    }

    private func cancelWaiting() {
        waitTask?.cancel()
        waitTask = nil
        waitingChannel = nil
    }

    private func waitForIdle(_ branch: String) {
        cancelWaiting()
        waitingChannel = branch
        let now = Date(), reason = busyReason()
        update {
            $0.waitForWork(at: now, retry: Self.retry, reason: reason)
        }
        report(["status": "waiting", "current": revision, "reason": reason])
        let task = DispatchWorkItem { [weak self] in self?.resumeWhenIdle() }
        waitTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.retry, execute: task)
    }

    private func acknowledgeInstallation() {
        let journal = updates.appendingPathComponent("transaction.json")
        guard let data = try? Data(contentsOf: journal),
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let token = InstallAck.token(record, app: Bundle.main.bundleURL.path, revision: revision) {
            if record["restoreLogin"] as? Bool == true {
                do { try SMAppService.mainApp.register() }
                catch { report(["status": "failed", "detail": "Login item registration failed: \(error)"]) }
            }
            let updates = updates, revision = revision
            let ack = { [weak self] in
                InstallAck.write(token: token, revision: revision, in: updates)
                // The installer records the optional result only after this ACK.
                DispatchQueue.main.async { self?.refreshInstallResult(attempts: 25) }
            }
            guard record["remote"] as? Bool == true else { return ack() }
            // Started from the phone page: only a page that answers again counts as started; stop asking a little
            // before the installer gives up, so no late acknowledgement is left behind.
            let seconds = (record["ackSeconds"] as? Double ?? 180) - 10
            InstallAck.whenReady(phoneReady, until: Date().addingTimeInterval(seconds), then: ack)
        } else if record["phase"] as? String == "failed", record["restoreLogin"] as? Bool == true {
            try? SMAppService.mainApp.register()
        }
    }

    private func refreshInstallResult(attempts: Int) {
        guard attempts > 0, !checking, !installing else { return }
        schedule(after: 2) { updater in
            guard !updater.checking, !updater.installing else { return }
            let state = updater.loadState()
            if state["status"] == "updated", state["current"] == updater.revision {
                updater.reported = state
                updater.status = Self.describe(state)
                if ["failed", "running"].contains(state["lastCompanion"] ?? "") {
                    updater.setAvailable(updater.revision)
                }
                if state["lastCompanion"] != nil { return }
            }
            updater.refreshInstallResult(attempts: attempts - 1)
        }
    }

    struct Failure: Error, CustomStringConvertible { let description: String }

    // MARK: Phone page (PhoneServer: GET /api/update, POST /api/update/check, POST /api/update/install)

    /// What the phone page's update screen shows. `last` is the last install's result, kept across checks.
    func phoneState(at now: Date = Date()) -> [String: Any] {
        var state: [String: Any] = ["current": revision, "channel": channel, "channelLabel": UpdateChannel.label(channel),
                                    "status": reported["status"] ?? "", "text": status, "busy": checking || installing,
                                    "waiting": waitingChannel != nil, "work": activeWork()]
        if let available { state["available"] = available }
        if let next = reported["next"] { state["next"] = next }
        if let p = progress {
            state["progress"] = ["stage": p.stage + 1, "count": UpdateProgress.count, "summary": p.summary(at: now),
                                 "line": p.line, "failed": p.failed, "waiting": p.waiting]
        }
        let saved = loadState()
        if let result = saved["lastResult"], !result.isEmpty {
            state["last"] = ["result": result, "detail": saved["lastDetail"] ?? "", "revision": saved["lastRevision"] ?? "",
                             "at": saved["lastAt"] ?? "", "remote": saved["lastRemote"] == "1",
                             "log": saved["lastLog"] ?? ""]
        }
        return state
    }

    /// nil when a check started; otherwise why not.
    func phoneCheck() -> String? {
        guard !checking, !installing, waitingChannel == nil else { return L("이미 업데이트 작업 중이에요.", "An update step is already running.") }
        check()
        return nil
    }

    /// nil when the install started; otherwise why not. Only a version a check found is installed from the phone.
    func phoneInstall() -> String? {
        guard !checking, !installing else { return L("이미 업데이트 작업 중이에요.", "An update step is already running.") }
        guard waitingChannel == nil else { return L("업데이트가 준비돼 작업이 끝나길 기다리는 중이에요.", "The update is prepared and waits for running work to finish.") }
        guard available != nil else { return L("설치할 새 버전이 없어요. 먼저 확인해 주세요.", "No new version to install. Check first.") }
        install(remote: true)
        return nil
    }

    /// A failed Update Now, also kept as the last install's result.
    private func reportFailedInstall(_ detail: String, remote: Bool) {
        report(["status": "failed", "current": revision, "detail": detail, "lastResult": "failed", "lastDetail": detail,
                "lastRevision": "", "lastAt": ISO8601DateFormatter().string(from: Date()), "lastRemote": remote ? "1" : "", "lastLog": ""])
    }

    @discardableResult
    private func git(_ arguments: String..., timeout: TimeInterval = 60) throws -> String {
        try gitStep(arguments, timeout)
    }

    /// Git in the update checkout, for ChannelStep.
    private var gitStep: ChannelStep.Git {
        { [unowned self] arguments, timeout in
            try self.execute(["/usr/bin/git", "-C", self.root.path] + arguments, timeout: timeout, step: "git " + (arguments.first ?? ""))
        }
    }

    private func shell(_ arguments: [String], timeout: TimeInterval, step: String) throws {
        _ = try execute(["/usr/bin/env"] + arguments, timeout: timeout, step: step, live: true)
    }

    private func cleanEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        for key in ["PWD", "OLDPWD", "ANTHROPIC_API_KEY", "OPENAI_API_KEY", "GEMINI_API_KEY", "GOOGLE_API_KEY"] { env.removeValue(forKey: key) }
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        env["AI_INSTALL_DIR"] = target.deletingLastPathComponent().path
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        return env
    }

    /// `live`: each piece of output shows its last line under the bar, so a stalled step is visible.
    private func execute(_ command: [String], timeout: TimeInterval, step: String, directory: URL? = nil, live: Bool = false) throws -> String {
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        process.currentDirectoryURL = directory ?? root
        process.environment = cleanEnvironment()
        process.standardOutput = out
        process.standardError = out
        process.standardInput = FileHandle.nullDevice
        try process.run()
        var data = Data()
        let reader = DispatchQueue(label: "updater-read"), done = DispatchSemaphore(value: 0)
        reader.async {
            while true {
                let chunk = out.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                data.append(chunk)
                if live, let line = UpdateProgress.lastLine(chunk) {
                    self.update { $0.show(line) }
                }
            }
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            DebateCancellation.end(process)
            process.waitUntilExit()
            throw Failure(description: L("\(step) 시간 초과", "\(step) timed out"))
        }
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            throw Failure(description: L("\(step) 실패", "\(step) failed") + (text.isEmpty ? "" : ": " + String(text.suffix(160))))
        }
        return text
    }

    // MARK: State

    private func loadState() -> [String: String] {
        guard let data = try? Data(contentsOf: stateFile),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return [:] }
        return json
    }

    private func report(_ state: [String: String], save: Bool = true) {
        var state = state
        state["at"] = ISO8601DateFormatter().string(from: Date())
        if save {
            // The last install's result stays until the next install replaces it.
            for (key, value) in loadState() where key.hasPrefix("last") && state[key] == nil { state[key] = value }
            try? FileManager.default.createDirectory(atPath: AccountStore.supportDir, withIntermediateDirectories: true)
            if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: stateFile, options: .atomic)
            }
        }
        let text = Self.describe(state)
        DispatchQueue.main.async { self.reported = state; self.status = text }
    }

    static func describe(_ s: [String: String]) -> String {
        func short(_ rev: String?) -> String { String((rev ?? "").prefix(7)) }
        let when: String = {
            guard let at = s["at"].flatMap({ ISO8601DateFormatter().date(from: $0) }) else { return "" }
            let f = DateFormatter()
            f.locale = Locale(identifier: AppLanguage.current == .korean ? "ko_KR" : "en_US")
            f.dateFormat = Calendar.current.isDateInToday(at) ? "a h:mm" : "M/d a h:mm"
            return " · " + f.string(from: at)
        }()
        if ["companion", "updated"].contains(s["status"] ?? "") {
            if s["lastCompanion"] == "foreign" {
                return L("다른 위치에 있거나 서명을 확인할 수 없는 동반 앱은 그대로 뒀어요.", "Companion app left in place. Check its location or signature.") + when
            }
            if s["lastCompanion"] == "running" {
                return L("동반 앱 종료 후 다음 업데이트 확인 때 교체해요.", "The next update check after the companion quits will finish installing it.") + when
            }
            if s["lastCompanion"] == "failed" {
                return L("본체는 최신이에요. 동반 앱 설치 실패 · ‘지금 업데이트’로 재시도해 주세요.", "Main app up to date. Companion install failed. Click Update Now to retry.") + when
            }
        }
        switch s["status"] ?? "" {
        case "companion": return L("동반 앱 설치 또는 업데이트가 있어요.", "Companion app install or update available.") + when
        case "checking": return L("새 버전 확인 중…", "Checking for a new version…")
        case "testing": return L("새 버전(\(short(s["next"]))) 시험 중…", "Testing new version \(short(s["next"]))…")
        case "building": return L("새 버전(\(short(s["next"]))) 준비 중…", "Preparing new version \(short(s["next"]))…")
        case "available": return L("새 버전(\(short(s["next"])))이 있어요. '지금 업데이트'를 눌러 설치해요", "New version \(short(s["next"])) is available. Click Update Now to install") + when
        case "waiting": return L("업데이트 준비 완료 · 작업 중이라 교체 대기 · 끝나면 자동 적용해요", "Update prepared · waiting for active work to finish before replacing the app")
            + (s["reason"].map { $0.isEmpty ? "" : " (\($0))" } ?? "")
        case "resuming": return L("작업 완료 확인 · 준비된 업데이트를 적용해요", "Work finished · applying prepared update")
        case "current": return L("최신 버전이에요 (\(short(s["current"])))", "Up to date (\(short(s["current"])))") + when
        case "updated":
            if s["previous"] == nil || s["previous"] == s["current"] {
                return L("설치됨: \(short(s["current"]))", "Installed: \(short(s["current"]))") + when
            }
            return L("업데이트됨: \(short(s["previous"])) → \(short(s["current"]))", "Updated: \(short(s["previous"])) → \(short(s["current"]))") + when
        case "postponed": return L("다른 업데이트 작업 중이에요", "Another update step is running") + when
        case "local-changes": return L("이 맥에서 고친 코드가 있어 건너뛰었어요", "Skipped: this Mac has its own code changes") + when
        case "local-commits": return L("이 맥에만 있는 커밋이 있어 건너뛰었어요", "Skipped: this Mac has commits not on GitHub") + when
        case "other-branch":
            let head = s["detail"] ?? "?"
            return L("업데이트 소스가 stable·main이 아닌 \(head) 브랜치에 있어 건너뛰었어요", "Skipped: the update source is on \(head), not stable or main") + when
        case "local-build": return L("이 맥의 앱은 GitHub에 아직 없는 로컬 빌드라 비교할 수 없어 기다려요. push하면 다시 확인해요 (오래된 설치본이면 설치 스크립트로 다시 설치해 주세요)", "Waiting: this Mac runs a local build that is not on GitHub yet, so it cannot be compared. It checks again once pushed (for an old install, reinstall with the installer)") + when
        case "channel-changed": return L("채널이 바뀌어 설치를 취소했어요", "Installation cancelled: the channel changed") + when
        case "ahead":
            let label = UpdateChannel.label(s["channel"] ?? "stable")
            return L("이 맥의 앱이 \(label)보다 새 버전이에요. \(label)이 따라잡으면 업데이트돼요",
                     "This Mac already runs a newer version than \(label); it updates once \(label) catches up") + when
        case "unavailable": return L("업데이트 소스를 준비하지 못했어요", "Update source is unavailable")
        case "failed" where s["lastResult"] == "rolled-back" && s["lastDetail"] == s["detail"]:
            return L("새 버전이 제대로 켜지지 않아 이전 버전으로 되돌렸어요: ", "The new version did not start properly; went back to the previous one: ") + (s["detail"] ?? "") + when
        case "failed": return L("업데이트 실패, 지금 버전을 그대로 써요: ", "Update failed; keeping this version: ") + (s["detail"] ?? "") + when
        default: return ""
        }
    }
}

/// The new app's "I started" for install_app.py (`<token>.ack`). Without it in time the installer puts the previous app back.
enum InstallAck {
    /// The token to acknowledge when this launch is the one the transaction started; nil otherwise.
    static func token(_ record: [String: Any], app: String, revision: String) -> String? {
        guard record["phase"] as? String == "starting", record["target"] as? String == app,
              record["revision"] as? String == revision, let token = record["token"] as? String,
              UUID(uuidString: token) != nil else { return nil }
        return token
    }

    static func write(token: String, revision: String, in updates: URL) {
        let confirmation: [String: Any] = ["revision": revision, "pid": ProcessInfo.processInfo.processIdentifier]
        if let ack = try? JSONSerialization.data(withJSONObject: confirmation) {
            try? ack.write(to: updates.appendingPathComponent(token + ".ack"), options: .atomic)
        }
    }

    /// Asks `ready` every `every` seconds and acknowledges the first time it says yes; after `deadline` it stops
    /// asking and never acknowledges. `ready` calls back on the main queue.
    static func whenReady(_ ready: @escaping (@escaping (Bool) -> Void) -> Void, every: TimeInterval = 2, until deadline: Date,
                          then ack: @escaping () -> Void) {
        ready { ok in
            guard Date() < deadline else { return }
            if ok { return ack() }
            DispatchQueue.main.asyncAfter(deadline: .now() + every) { whenReady(ready, every: every, until: deadline, then: ack) }
        }
    }
}

/// The update channels: stable (default) and main, the beta channel where new changes arrive first.
enum UpdateChannel {
    static let all = ["stable", "main"]
    static let key = "updateChannel"
    static var current: String { valid(UserDefaults.app.string(forKey: key)) }
    static func valid(_ name: String?) -> String { name.flatMap { all.contains($0) ? $0 : nil } ?? "stable" }
    /// An install started on `started` goes on only while that is still the chosen channel (nil: no channel, e.g. moving a development build).
    static func proceeds(started: String?, now: String) -> Bool { started == nil || started == now }
    static func label(_ name: String) -> String { name == "main" ? L("베타(main)", "beta (main)") : name }
    /// The branch this app was built from (written by build_app.sh); "main" shows as Beta.
    static var built: String { Bundle.main.object(forInfoDictionaryKey: "AIUpdateChannel") as? String ?? "" }
}

/// One look at an update channel from the app's private checkout: what it found, and how to move there.
struct ChannelStep {
    enum Outcome: Equatable { case current, newer, ahead, localBuild, localCommits, otherBranch }
    typealias Git = (_ arguments: [String], _ timeout: TimeInterval) throws -> String
    let branch: String, head: String, old: String, new: String, outcome: Outcome
    /// The user picked the other channel: the checkout follows it.
    var switching: Bool { head != branch }

    /// Fetches `branch` and compares it with the checkout and with `revision`, the running app's commit.
    /// The checkout is cloned with one branch only, so the fetched commit is read from FETCH_HEAD.
    static func look(branch: String, revision: String, git: Git) throws -> ChannelStep {
        let head = try git(["rev-parse", "--abbrev-ref", "HEAD"], 60), old = try git(["rev-parse", "HEAD"], 60)
        func step(_ new: String, _ outcome: Outcome) -> ChannelStep {
            ChannelStep(branch: branch, head: head, old: old, new: new, outcome: outcome)
        }
        guard UpdateChannel.all.contains(head) else { return step(old, .otherBranch) }
        _ = try git(["fetch", "-q", "origin", branch], 90)
        let new = try git(["rev-parse", "FETCH_HEAD"], 60)
        func ancestor(_ a: String, _ b: String) -> Bool { (try? git(["merge-base", "--is-ancestor", a, b], 60)) != nil }
        func known(_ commit: String) -> Bool { (try? git(["cat-file", "-e", commit + "^{commit}"], 60)) != nil }
        // Compare against the running app, not only the checkout (a failed build may leave the checkout newer).
        if revision == new {
            if head != branch { _ = try git(["checkout", "-q", "-B", branch, new], 60) }
            return step(new, .current)
        }
        if head == branch && !ancestor(old, new) { return step(new, .localCommits) }
        if !revision.isEmpty {
            // A build from the other channel may be ahead of this one: never go back.
            for other in UpdateChannel.all where other != branch && !known(revision) {
                _ = try? git(["fetch", "-q", "origin", other], 90)
            }
            // A commit GitHub does not have (a local build not pushed yet) cannot be compared: wait.
            if !known(revision) { return step(new, .localBuild) }
            if !ancestor(revision, new) { return step(new, .ahead) }
        }
        return step(new, .newer)
    }

    /// Compare the real binary revision every time, including after companion-only
    /// updates. Never mark the main binary as built from a revision it did not run.
    func mainUnchanged(revision: String, git: Git) -> Bool {
        if outcome == .current { return true }
        guard outcome == .newer, !revision.isEmpty else { return false }
        return (try? git(["diff", "--quiet", revision, new, "--", ".", ":(exclude)apps/**"], 60)) != nil
    }

    /// Moves the checkout to the new commit: a fast-forward, or onto the other channel's branch.
    func advance(_ git: Git) throws {
        if switching { _ = try git(["checkout", "-q", "-B", branch, new], 60) }
        else { _ = try git(["merge", "--ff-only", "-q", new], 60) }
    }

    /// After failed tests or build: back to the branch and commit the running app came from.
    func restore(_ git: Git) {
        if switching { _ = try? git(["checkout", "-q", "--force", "-B", head, old], 60) }
        else { _ = try? git(["reset", "-q", "--hard", old], 60) }
    }
}

/// The five steps of Update Now, as one bar: fetch, test, build, prepare the installer, restart.
/// The time left comes from how long each step took in the last successful update on this Mac.
struct UpdateProgress: Equatable {
    static let count = 5
    static var names: [String] { [L("받기", "Fetch"), L("시험", "Test"), L("빌드", "Build"), L("설치 준비", "Prepare"), L("재시작", "Restart")] }
    private static var doing: [String] { [L("받는 중", "Fetching"), L("시험 중", "Testing"), L("빌드 중", "Building"), L("설치 준비 중", "Preparing"), L("재시작 중", "Restarting")] }
    static let key = "updateStepSeconds"
    /// Output older than this reads as "no output for N s" under the bar.
    static let quietAfter: TimeInterval = 30

    var stage = 0
    var started = Date(), stageStarted = Date()
    var line = "", lineAt = Date()
    var waiting = false, failed = false
    var waitCheckedAt: Date?, waitNextAt: Date?
    /// What the swap waits for (Updater.held), shown after the countdown.
    var waitReason = ""
    /// Steps not run this time (a build made earlier was reused).
    var skipped: Set<Int> = []
    /// How long each finished step took this time.
    var seconds: [Int: TimeInterval] = [:]
    /// How long each step took last time; empty before the first update.
    var estimates: [Int: TimeInterval] = [:]

    init(estimates: [Int: TimeInterval] = [:], at now: Date = Date()) {
        self.estimates = estimates
        started = now; stageStarted = now; lineAt = now
    }

    mutating func move(to next: Int, at now: Date = Date()) {
        guard next > stage, next < Self.count else { return }
        seconds[stage] = now.timeIntervalSince(stageStarted)
        for skippedStage in stage + 1 ..< next { skipped.insert(skippedStage) }
        stage = next; stageStarted = now
        line = ""; lineAt = now
        waiting = false
    }

    mutating func waitForWork(at now: Date = Date(), retry: TimeInterval, reason: String = "") {
        waiting = true
        waitReason = reason
        waitCheckedAt = now
        waitNextAt = now.addingTimeInterval(retry)
    }

    mutating func show(_ text: String, at now: Date = Date()) { line = text; lineAt = now }

    /// Seconds left; nil while some remaining step has no time from last time. Restarting takes seconds and is not counted.
    func remaining(at now: Date) -> TimeInterval? {
        var left: TimeInterval = 0
        for step in stage ..< Self.count - 1 where !skipped.contains(step) {
            guard let last = estimates[step] else { return nil }
            left += step == stage ? max(0, last - now.timeIntervalSince(stageStarted)) : last
        }
        return left
    }

    /// How full the current step's segment is; nil when there is no time from last time.
    func fraction(at now: Date) -> Double? {
        guard let last = estimates[stage], last > 0 else { return nil }
        return min(0.95, max(0.05, now.timeIntervalSince(stageStarted) / last))
    }

    /// Seconds without new output while testing or building, once past `quietAfter`.
    func quiet(at now: Date) -> TimeInterval? {
        guard (1...2).contains(stage), !waiting, !failed else { return nil }
        let silent = now.timeIntervalSince(lineAt)
        return silent >= Self.quietAfter ? silent : nil
    }

    /// "2/5 시험 중 · 3분 12초 지남 · 약 6분 남음"
    func summary(at now: Date) -> String {
        let step = "\(stage + 1)/\(Self.count) "
        if failed { return step + L("\(Self.names[stage])에서 멈췄어요", "Stopped at \(Self.names[stage])") }
        if waiting {
            let seconds = max(0, Int(ceil((waitNextAt ?? now).timeIntervalSince(now))))
            let ago = max(0, Int(now.timeIntervalSince(waitCheckedAt ?? now)))
            return L("준비 완료 · 교체 대기 · \(ago)초 전 확인 · \(seconds)초 후 재확인", "Ready · waiting to replace app · checked \(ago)s ago · checking again in \(seconds)s")
                + (waitReason.isEmpty ? "" : " · " + waitReason)
        }
        var text = step + Self.doing[stage] + " · " + L("\(Self.duration(now.timeIntervalSince(started))) 지남", "\(Self.duration(now.timeIntervalSince(started))) elapsed")
        if let left = remaining(at: now), stage < Self.count - 1 {
            let minutes = max(1, Int((left / 60).rounded(.up)))
            text += left < 60 ? L(" · 1분 안에 끝나요", " · under a minute left") : L(" · 약 \(minutes)분 남음", " · about \(minutes) min left")
        }
        return text
    }

    /// "3분 12초" / "3m 12s"
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds)), minutes = total / 60, rest = total % 60
        if minutes == 0 { return L("\(rest)초", "\(rest)s") }
        return L("\(minutes)분 \(rest)초", "\(minutes)m \(rest)s")
    }

    /// The last non-empty line of a piece of output, without terminal colors.
    static func lastLine(_ data: Data) -> String? {
        let text = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.last(where: { !$0.isEmpty })
        return line.map { String($0.prefix(160)) }
    }

    /// The step times saved after the last successful update.
    static var saved: [Int: TimeInterval] {
        let stored = UserDefaults.app.dictionary(forKey: key) as? [String: Double] ?? [:]
        return Dictionary(uniqueKeysWithValues: stored.compactMap { name, seconds in Int(name).map { ($0, seconds) } })
    }

    /// Keeps this update's step times; steps it skipped keep last time's.
    static func remember(_ progress: UpdateProgress) {
        var times = progress.estimates
        for (step, seconds) in progress.seconds where !progress.skipped.contains(step) { times[step] = seconds }
        UserDefaults.app.set(Dictionary(uniqueKeysWithValues: times.map { (String($0.key), $0.value) }), forKey: key)
    }
}
