import Foundation
import AILocalization
import AIProjects
import AIRuntime
import AIWorkspace

// Copies the app merges into main by itself (docs/WORKTREES.md "Auto merge"): a copy order's run that ended done
// (OpenRooms.finish) and a sub-room part that reported once its turn ended (SplitScheduler.splitTurnEnded). The app runs
// one fixed sequence, no AI in between: checks, latest main into the copy, the project's `test` in the copy, then the
// merge into main onto the very HEAD it tested with. Anything in the way leaves the card as before with the reason
// (`held`), also in the inbox; conflicts go back to the copy's AI once. Its result reaches the coordinator with the
// order's result (news waits while it runs), a split's main room with its join turn. Main thread; Git on one queue, so
// the app merges one copy at a time (the repository's locks still guard against everything else).
final class CopyAutoMerge {
    private weak var host: Discussion?
    private weak var rooms: OpenRooms?
    private let queue = DispatchQueue(label: "AIChat.copyAutoMerge", qos: .utility)
    static var testTimeout: TimeInterval = 2700

    init(host: Discussion?, rooms: OpenRooms) { self.host = host; self.rooms = rooms }

    enum Source: Equatable { case order(coordinator: UUID, id: Int, run: UUID), part(SubRoomLink) }
    struct Job { var source: Source; var project: ProjectBinding; var tree: SubWork.Tree; var owned: [String]; var retried: Bool }
    enum Outcome: Equatable { case merged(String), held(String), sendBack([String]), nothing }

    private var enabled: Bool { host?.model.autoMergeCopies == true }
    private func working(_ path: String) -> Bool { rooms?.merging.contains(path) == true }
    // The tokens of the jobs in line or running, by copy path: quitting cancels them (cancelAll).
    private var tokens: [String: DebateCancellation] = [:]
    private static let installingWait: TimeInterval = 5

    @discardableResult
    private func begin(_ source: Source, _ project: ProjectBinding, _ tree: SubWork.Tree, phase: MergeProgress.Phase? = nil) -> MergeProgress? {
        rooms?.begin(tree.path, project: project.groupKey, source: source, root: project.root, phase: phase)
    }
    private func end(_ path: String) { tokens[path] = nil; rooms?.end(path) }

    // Quitting: every copy in line or testing stops, and its test's child processes die with the token. Nothing is recorded
    // for them (finish), so the next launch's tidy finds them as before.
    func cancelAll() { for token in tokens.values { token.cancel() } }

    // MARK: Triggers

    // A copy order ended: each run that finished its work in a copy nobody decided on yet.
    func orderEnded(_ store: OrderStore, _ id: Int) {
        guard enabled, let host, let rooms, let order = store.book.order(id), order.state.ended,
              let project = rooms.project(coordinator: order.coordinator) else { return }
        // The order that went on in another's copy failed or was stopped: that copy goes in line as if it had ended alone,
        // with what the later one left in it.
        if order.state != .done, let before = order.continues { return orderEnded(store, before) }
        for run in order.runs where run.state == .done && order.state == .done && run.rejection == nil && run.review == nil && run.held == nil {
            guard let root = run.root, let branch = run.branch, !working(root),
                  let tree = run.seat.flatMap({ seat in host.conversations.first { $0.id == seat } })?.seatOf?.tree,
                  tree.path == root, tree.branch == branch else { continue }
            let same = store.book.orders.flatMap(\.runs).filter { $0.root == root }
            // An order still to run in this copy goes on there first (also one continuing this one); its own end tries again.
            if store.book.orders.contains(where: { o in !o.state.ended && (o.runs.contains { $0.root == root } || o.place == .of(id) || o.continues == id || o.place == .own && o.room == order.room) }) { continue }
            let source = Source.order(coordinator: order.coordinator, id: id, run: run.id)
            if same.contains(where: { $0.review == .requested }) {
                hold(source, L("수정 요청한 사본이라 자동으로 합치지 않았어요.", "Changes were requested on this copy, so it was not merged automatically.")); continue
            }
            guard host.conversation(order.coordinator).workspace?.isFullAuto == true else {
                hold(source, Self.notFullAuto); continue
            }
            start(Job(source: source, project: project, tree: tree, owned: [], retried: same.contains { $0.sentBack == true }))
        }
    }

    // A sub-room reported and its turn ended.
    func partReported(_ link: SubRoomLink) {
        guard enabled, let host, let split = SplitStore.shared.split(link.room, link.split),
              let part = split.parts.first(where: { $0.n == link.n }), part.state == .reported, !part.live, !part.removed,
              part.review == nil, part.held == nil, let tree = part.tree, !working(tree.path) else { return }
        let main = host.conversations.first { $0.id == split.room }
        guard let project = main?.workspace?.project.flatMap({ $0.root == split.repo ? $0 : nil }) ?? (try? ProjectProcess.inspect(split.repo)) else { return }
        guard main?.workspace?.isFullAuto == true else { return hold(.part(link), Self.notFullAuto) }
        start(Job(source: .part(link), project: project, tree: tree, owned: part.owned, retried: part.sentBack == true))
    }

    // Its test runs the copy's own code outside the AI's sandbox, which a chat not in full auto asks for on a card.
    static let notFullAuto = L("완전 자동이 아니라 사본의 테스트를 자동으로 돌리지 않았어요.", "Not in full auto, so the copy's test did not run by itself.")

    // MARK: The sequence

    // Counted from the moment it is in line (OpenRooms.mergeJobs), so an update cannot swap in between.
    private func start(_ job: Job) {
        let token = DebateCancellation()
        tokens[job.tree.path] = token
        enqueue(job, token, begin(job.source, job.project, job.tree))
    }
    // A swap already installing would restart the app under the test: wait for it to end or for the quit.
    private func enqueue(_ job: Job, _ token: DebateCancellation, _ progress: MergeProgress?) {
        if token.isCancelled { return end(job.tree.path) }
        if host?.updateInstalling() == true {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.installingWait) { [weak self] in self?.enqueue(job, token, progress) }
            return
        }
        // Phases and stages go to the job on the main queue; the test's lines go to its log at once, from the pipes' threads.
        let path = job.tree.path
        let report: (MergeProgress.Update) -> Void = { [weak self] update in
            if case .test(let event) = update { progress?.feed(event); return }
            DispatchQueue.main.async { self?.rooms?.report(path, update) }
        }
        queue.async { [weak self] in
            let outcome = token.isCancelled ? .nothing : Self.steps(job, token: token, report: report)
            DispatchQueue.main.async { self?.finish(job, outcome, token: token) }
        }
    }

    // Off the main thread. Main moved during the test: back to taking main in, once. `report`: each phase as it starts and the
    // test's lines (MergeProgress).
    static func steps(_ job: Job, token: DebateCancellation? = nil, report: ((MergeProgress.Update) -> Void)? = nil) -> Outcome {
        let project = job.project, tree = job.tree
        do {
            for _ in 0..<2 {
                report?(.phase(.checking))
                let review = try SubWork.review(project, tree)
                if review.dirty { return .held(L("사본에 커밋하지 않은 변경이 있어요.", "The copy has uncommitted changes.")) }
                if review.commits.isEmpty { return .nothing }   // already in main: the tidy records it
                if !job.owned.isEmpty {
                    let outside = try SubWork.outside(project, tree, owned: job.owned)
                    if !outside.isEmpty { return .held(L("맡은 범위 밖 파일을 바꿨어요: ", "It changed files outside its part: ") + outside.prefix(20).joined(separator: ", ")) }
                }
                if let why = SubWork.untestable(project) { return .held(why) }   // untested work is never merged
                report?(.phase(.takingMain))
                let (main, conflicts) = try SubWork.takeMain(project, tree, keep: !job.retried)
                if !conflicts.isEmpty {
                    if job.retried { return .held(L("최신 main과의 충돌이 풀리지 않았어요: ", "Conflicts with the latest main were not resolved: ") + conflicts.joined(separator: ", ")) }
                    report?(.phase(.sentBack))
                    return .sendBack(conflicts)
                }
                let tip = try SubWork.review(project, tree).tip
                report?(.phase(.testing))
                let trace = TestTrace()
                switch SubWork.test(project, tree, token: token, timeout: testTimeout, events: { trace.feed($0); report?(.test($0)) }) {
                case .none(let why): return .held(why)
                case .failed(let tail):
                    // Only when the output names the failed tests; else (or a rerun that fails) as before: the card / sent back.
                    guard let names = trace.failed, !names.isEmpty else { return .held(L("테스트가 실패했어요.", "The test failed.") + "\n" + tail) }
                    guard let again = runOnly(names, project, tree, token: token, report: report, stage: L("실패한 테스트 다시 실행", "Rerunning failed tests"), timeout: rerunTimeout), again.ok else {
                        return .held(L("테스트가 실패했어요. 실패한 테스트만 다시 실행해도 실패했어요: ", "The test failed, and failed again when only the failed tests were rerun: ") + names.joined(separator: ", ") + "\n" + tail)
                    }
                    for name in names { flakyRecorder(tree.path, name, "passed on automatic rerun") }
                    // The failure stopped the run: tests that never finished passing in it never ran (or not to the end). One more run for them.
                    if let why = unfinished(names, trace, project, tree, token: token, report: report) { return .held(why) }
                case .passed: break
                }
                report?(.phase(.merging))
                if let sha = try SubWork.mergeTested(project, tree, tip: tip, main: main, owned: job.owned, strict: !job.owned.isEmpty) { return .merged(sha) }
            }
            return .held(L("테스트하는 동안 main이 또 바뀌었어요.", "Main moved again while the copy was tested."))
        } catch { return .held(error.localizedDescription) }
    }

    // MARK: Rerun of failed tests

    static var rerunTimeout: TimeInterval = 900
    // Each test that failed and passed on the rerun is noted flaky (tools/tests/run_log.py flaky); a test sets this.
    static var flakyRecorder: (_ tree: String, _ test: String, _ why: String) -> Void = { tree, test, why in
        _ = try? ProjectProcess.run("/usr/bin/python3", ["-B", "tools/tests/run_log.py", "flaky", test, "--why", why], cwd: tree, guarded: true,
                                    extra: ProcessInfo.processInfo.environment.filter { $0.key == "AI_ILLUMINATI_TEST_RUNS" })
    }

    // The tests named alone, in one run, one at a time: the project's own `test` command (main's config, checked again: the test
    // ran the copy's code) under env, as the test script's AI_ILLUMINATI_TEST_ONLY and AI_ILLUMINATI_TEST_JOBS=1 ask. ok: it exited 0
    // and really started each of them (a command that ignores the names proves nothing). nil: the command cannot be run safely.
    private static func runOnly(_ names: [String], _ project: ProjectBinding, _ tree: SubWork.Tree, token: DebateCancellation?,
                                report: ((MergeProgress.Update) -> Void)?, stage: String, timeout: TimeInterval) -> (ok: Bool, trace: TestTrace)? {
        let config = ".ai-illuminati.json"
        guard let mine = FileManager.default.contents(atPath: project.root + "/" + config), FileManager.default.contents(atPath: tree.path + "/" + config) == mine,
              let prepared = try? ProjectCommands.prepare("test", root: tree.path) else { return nil }
        report?(.test(.stage(n: 1, total: 1, name: stage)))
        report?(.test(.line(names.joined(separator: ", "))))
        let trace = TestTrace(), gate = NSLock()
        let reply = try? ProjectProcess.run("/usr/bin/env", ["AI_ILLUMINATI_TEST_JOBS=1", "AI_ILLUMINATI_TEST_ONLY=" + names.joined(separator: ","), prepared.executable] + prepared.args,
                                            cwd: tree.path, token: token, deadline: Date().addingTimeInterval(timeout), guarded: true, onLine: { raw in
            gate.lock(); defer { gate.unlock() }
            if let event = TestTrace.event(raw) { trace.feed(event); report?(.test(event)) }
        })
        return (reply?.status == 0 && names.allSatisfy(trace.started.contains), trace)
    }

    // Every test of the copy's test program, in order: the runTest("name", …) lines of tools/tests/mode2.swift, the file
    // run_mode2.sh compiles and AI_ILLUMINATI_TEST_ONLY selects from. nil: no such file or no names in it.
    static func allTests(_ tree: SubWork.Tree) -> [String]? {
        guard let text = try? String(contentsOfFile: tree.path + "/tools/tests/mode2.swift", encoding: .utf8) else { return nil }
        var seen = Set<String>()
        let names = text.split(separator: "\n").compactMap { line -> String? in
            let rest = line.dropFirst(9)
            guard line.hasPrefix("runTest(\""), let end = rest.firstIndex(of: "\"") else { return nil }
            let name = String(rest[..<end])
            return seen.insert(name).inserted ? name : nil
        }
        return names.isEmpty ? nil : names
    }

    // After the failed tests passed alone: the tests the first run did not finish passing (stopped shards, never claimed, after the
    // failure), in one run. nil: none left, or all passed; else the card's reason (also when the list of tests is not known).
    private static func unfinished(_ failed: [String], _ first: TestTrace, _ project: ProjectBinding, _ tree: SubWork.Tree, token: DebateCancellation?,
                                   report: ((MergeProgress.Update) -> Void)?) -> String? {
        guard let all = allTests(tree), failed.allSatisfy(all.contains) else {
            return L("실패한 테스트는 다시 실행하면 통과했지만, 전체 테스트 목록을 알 수 없어 첫 실행에서 멈춘 나머지 테스트를 확인하지 못했어요.",
                     "The failed test passed when rerun, but the full test list is unknown, so the tests the first run stopped before finishing were not checked.")
        }
        let passed = first.passed, rest = all.filter { !passed.contains($0) && !failed.contains($0) }
        if rest.isEmpty { return nil }
        let label = L("나머지 테스트 실행", "Running the tests that did not finish")
        guard let run = runOnly(rest, project, tree, token: token, report: report, stage: label, timeout: testTimeout) else {
            return L("나머지 테스트를 실행하지 못했어요: ", "The remaining tests could not be run: ") + rest.prefix(20).joined(separator: ", ")
        }
        if run.ok { return nil }
        let bad = run.trace.failed ?? rest.filter { !run.trace.started.contains($0) }
        return L("실패한 테스트는 다시 실행하면 통과했지만, 첫 실행에서 끝나지 않은 나머지 테스트가 실패했어요: ", "The failed test passed when rerun, but tests that had not finished in the first run failed: ")
            + (bad.isEmpty ? rest : bad).prefix(20).joined(separator: ", ")
    }

    // The tests a run left failed, read from the lines of its output (run_mode2.sh): "▶ name" before a test, "name: 1.2 s" after
    // it passed. A failing test never prints its end, so the one left open is it. A sharded run (stage 9) prints each shard's log
    // at its end under "shard K:" and the failed one as "FAIL: shard K": the other shards' open tests were only stopped. Nothing
    // open (a failure in another stage or outside runTest) is not parseable: `failed` is nil.
    final class TestTrace {
        private let lock = NSLock()
        private var open: [Int: String] = [:], shard = 0, sharded = false, failedShard: Int?
        private var begun: Set<String> = [], done: Set<String> = []
        var started: Set<String> { lock.lock(); defer { lock.unlock() }; return begun }
        var passed: Set<String> { lock.lock(); defer { lock.unlock() }; return done }
        var failed: [String]? {
            lock.lock(); defer { lock.unlock() }
            if let failedShard { return open[failedShard].map { [$0] } }
            return sharded ? nil : open[0].map { [$0] }
        }
        private static func number(_ pattern: String, _ text: String) -> Int? {
            guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
            return Int(text[range].filter(\.isNumber))
        }
        // The rerun's own raw lines (CopyTestEvent.parse is not public): ANSI out, trimmed; "▶ name" is a start.
        static func event(_ raw: String) -> CopyTestEvent? {
            let text = raw.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { return nil }
            return text.hasPrefix("▶ ") ? .current(text.dropFirst().trimmingCharacters(in: .whitespaces)) : .line(String(text.prefix(300)))
        }
        func feed(_ event: CopyTestEvent) {
            lock.lock(); defer { lock.unlock() }
            switch event {
            case .current(let name):   // "still running after …" lines also come as current: they hold spaces
                guard name.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil else { return }
                open[shard] = name; begun.insert(name)
            case .line(let text):
                if text.range(of: "^shard [0-9]+( \\(.*\\))?:$", options: .regularExpression) != nil, let k = Self.number("[0-9]+", text) { shard = k; sharded = true; open[k] = nil }
                else if text.hasPrefix("FAIL: shard "), let k = Self.number("^FAIL: shard [0-9]+", text) { failedShard = k }
                else if let colon = text.firstIndex(of: ":"), text.range(of: "^[A-Za-z_][A-Za-z0-9_]*: [0-9.]+ s$", options: .regularExpression) != nil,
                        open[shard] == String(text[..<colon]) { done.insert(String(text[..<colon])); open[shard] = nil }
            case .stage: break
            }
        }
    }

    private func finish(_ job: Job, _ outcome: Outcome, token: DebateCancellation) {
        // The last phase stays in the job for whoever still holds it (a conflict sent back already said so).
        switch outcome {
        case .merged, .nothing: rooms?.report(job.tree.path, .phase(.done))
        case .held: rooms?.report(job.tree.path, .phase(.held))
        case .sendBack: break
        }
        let shown = rooms?.mergeJobs[job.tree.path]
        end(job.tree.path)
        if token.isCancelled { return }   // the app is quitting: the cut test is no result
        switch outcome {
        case .merged(let sha): record(job.source, tree: job.tree, .autoMerged(sha))
        case .held(let why): hold(job.source, why)
        case .sendBack(let conflicts):
            if sendBack(job, conflicts) { return }   // the fix's end tries again, and is told then
            shown?.set(.held)   // it could not be sent: the card says held, not "sent back"
            hold(job.source, L("충돌 파일: ", "Conflicting files: ") + conflicts.joined(separator: ", "))
        case .nothing: break
        }
        tell(job.source)
    }

    // MARK: Records

    private func record(_ source: Source, tree: SubWork.Tree, _ decision: CopyDecision) {
        guard let host else { return }
        try? CopyReviewRecord(discussion: host).record(decision, for: Self.target(source, tree: tree))
    }
    static func target(_ source: Source, tree: SubWork.Tree) -> DiffTarget {
        switch source {
        case .order(let coordinator, let id, let run):
            return DiffTarget(root: tree.path, source: .orderRun(base: tree.base), label: "#\(id)", order: .init(coordinator: coordinator, id: id, run: run))
        case .part(let link): return .copy(tree, sub: link)
        }
    }

    private func hold(_ source: Source, _ why: String) {
        let why = String(why.prefix(2000))
        switch source {
        case .order(let coordinator, let id, let run):
            try? rooms?.store(coordinator: coordinator)?.update { book in
                guard let i = book.orders.firstIndex(where: { $0.id == id }), let j = book.orders[i].runs.firstIndex(where: { $0.id == run }) else { return }
                book.orders[i].runs[j].held = why
            }
        case .part(let link): SplitStore.shared.changePart(link) { $0.held = why }
        }
    }

    // Conflicts: the copy's AI resolves them in its copy (a sub-room as delegate_resync, an order as a new order in the
    // same copy, given by the app) and its end tries again. false: it could not be sent.
    private func sendBack(_ job: Job, _ conflicts: [String]) -> Bool {
        guard let host, let rooms else { return false }
        let ask = L("[AI Illuminati] 최신 main을 사본에 넣었더니 충돌이 났어요: ", "[AI Illuminati] Merging the latest main into your copy left conflicts in: ")
            + conflicts.joined(separator: ", ")
            + L(". 충돌을 풀고 git_commit으로 커밋해 주세요. 앱이 테스트한 뒤 다시 자동으로 합쳐요. main에 직접 합치지 마세요.",
                ". Resolve them and commit with git_commit. The app tests the copy and merges it again by itself; do not merge into main yourself.")
        switch job.source {
        case .part(let link):
            guard let split = SplitStore.shared.split(link.room, link.split), let part = split.parts.first(where: { $0.n == link.n }),
                  host.conversations.contains(where: { $0.id == part.room }) else { return false }
            SplitStore.shared.changePart(link) { $0.state = .ready; $0.conflicts = conflicts; $0.sha = nil; $0.sentBack = true }
            SplitStore.shared.change(link.room, link.split) { $0.paused = false; $0.delivered = false }
            host.splits.queueSub(part.room, question: ask)
        case .order(let coordinator, let id, let runID):
            guard let store = rooms.store(coordinator: coordinator), let order = store.book.order(id),
                  let run = order.runs.first, run.id == runID, let account = run.account else { return false }
            // The fix runs at the tier, model and effort of the order it fixes, not at a merge minimum (saves usage).
            let fix = OpenRooms.Ask(tier: run.tier ?? order.tier, kind: .merge, to: [account], model: run.model, effort: run.effort, text: ask, place: .of(id))
            do { try rooms.order(fix, room: order.room, coordinator: coordinator, byApp: true) }
            catch { return false }
            try? store.update { book in
                guard let i = book.orders.firstIndex(where: { $0.id == id }), let j = book.orders[i].runs.firstIndex(where: { $0.id == runID }) else { return }
                book.orders[i].runs[j].sentBack = true
            }
        }
        return true
    }

    // The coordinator hears it with the order's result (told again, so a result it read already comes back with the
    // merge); a split's main room with its join turn.
    private func tell(_ source: Source) {
        switch source {
        case .order(let coordinator, let id, _):
            guard let store = rooms?.store(coordinator: coordinator) else { return }
            try? store.update { book in if let i = book.orders.firstIndex(where: { $0.id == id }) { book.orders[i].told = false } }
            rooms?.wake(coordinator)
        case .part(let link): host?.splits.checkJoin(link.room)
        }
    }

    // MARK: The user's buttons

    // Copies the app left for the user (held), for the inbox here and on the phone.
    func waiting() -> [CopyWaiting] {
        guard let host, let rooms else { return [] }
        var all: [CopyWaiting] = []
        for chat in host.conversations where chat.coordinatorOf != nil {
            guard let book = rooms.store(coordinator: chat.id)?.book else { continue }
            for order in book.orders where order.coordinator == chat.id && order.state.ended {
                for run in order.runs where run.review?.finished != true && run.branch != nil {
                    guard let why = run.held, let root = run.root, FileManager.default.fileExists(atPath: root) else { continue }
                    all.append(CopyWaiting(source: .order(coordinator: chat.id, id: order.id, run: run.id), room: chat.id,
                                           name: chat.displayTitle() + " · #\(order.id) " + run.name, why: why, at: order.ended ?? order.at))
                }
            }
        }
        for (room, splits) in host.splitRecords where host.conversations.contains(where: { $0.id == room }) {
            for split in splits where !split.closed {
                for part in split.parts where !part.removed && part.state != .merged && part.review?.finished != true && part.tree != nil {
                    guard let why = part.held else { continue }
                    all.append(CopyWaiting(source: .part(SubRoomLink(room: room, split: split.id, n: part.n)), room: room,
                                           name: host.conversation(room).displayTitle() + L(" · 하위방 \(part.n)", " · sub-room \(part.n)"), why: why,
                                           at: part.finished ?? split.created))
                }
            }
        }
        return all
    }

    // Merge from the inbox (Mac panel, phone): as the card's Merge, on what the copy holds now. nil: started.
    // A copy still worked on, with uncommitted changes or nothing new is refused here, so the pressed button says why:
    // refused later, it only wrote the card's reason again, often the same one, and the button seemed to do nothing.
    func merge(_ item: CopyWaiting) -> String? {
        guard let host, let (project, tree, owned) = place(item.source) else { return L("사본을 찾지 못했어요.", "The copy was not found.") }
        guard !working(tree.path) else { return L("자동으로 합치는 중이에요.", "It is being merged automatically.") }
        if busy(item.source, tree) { return L("AI가 아직 이 사본에서 작업 중이에요. 끝난 뒤 다시 눌러 주세요.", "An AI is still working in this copy. Press Merge again when it is done.") }
        let review: SubWork.Review
        do { review = try SubWork.review(project, tree) } catch { return error.localizedDescription }
        if review.dirty { return L("사본에 커밋하지 않은 변경이 있어 아직 합칠 수 없어요. 그 사본의 AI가 커밋한 뒤 다시 눌러 주세요.",
                                   "The copy has uncommitted changes, so it cannot be merged yet. Have its AI commit them, then press Merge again.") }
        if review.commits.isEmpty { return L("합칠 커밋이 없어요.", "Nothing to merge.") }
        // Counted as a merge job only once it passes, so a refused press leaves nothing in line (OpenRooms.mergeJobs).
        begin(item.source, project, tree, phase: .merging)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var why: String?, merged: SubWork.Merge?
            do {
                merged = try SubWork.mergeReviewed(project, tree, review: review, owned: owned)
                if merged?.merged == nil { why = L("충돌 파일: ", "Conflicting files: ") + (merged?.conflicts ?? []).joined(separator: ", ") }
            } catch { why = error.localizedDescription }
            DispatchQueue.main.async {
                self?.end(tree.path)
                if let why { self?.hold(item.source, why); return }
                if let sha = merged?.merged { try? CopyReviewRecord(discussion: host).record(.merged(sha), for: Self.target(item.source, tree: tree), merge: merged) }
            }
        }
        return nil
    }

    // "Undo" on an auto-merged card: a revert commit in main (SubWork.revertMerge), then the card says reverted.
    func undo(_ source: Source, merge sha: String, done: @escaping (String?) -> Void) {
        guard let (project, _, _) = place(source) else { return done(L("사본을 찾지 못했어요.", "The copy was not found.")) }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try SubWork.revertMerge(project, sha) }
            DispatchQueue.main.async {
                switch result {
                case .success(let revert): self?.reverted(source, merge: sha, revert: revert); done(nil)
                case .failure(let error): done(error.localizedDescription)
                }
            }
        }
    }
    private func reverted(_ source: Source, merge sha: String, revert: String) {
        switch source {
        case .order(let coordinator, let id, let run):
            try? rooms?.store(coordinator: coordinator)?.update { book in
                guard let i = book.orders.firstIndex(where: { $0.id == id }), let j = book.orders[i].runs.firstIndex(where: { $0.id == run }),
                      book.orders[i].runs[j].review == .autoMerged(sha) else { return }
                book.orders[i].runs[j].review = .reverted(revert)
            }
            if let root = rooms?.project(coordinator: coordinator)?.root { rooms?.readMain(root) }
        case .part(let link): SplitStore.shared.changePart(link) { if $0.review == .autoMerged(sha) { $0.review = .reverted(revert) } }
        }
    }

    // An order not ended that runs in the copy, or the sub-room's turn still running.
    private func busy(_ source: Source, _ tree: SubWork.Tree) -> Bool {
        switch source {
        case .order(let coordinator, _, _):
            return rooms?.store(coordinator: coordinator)?.book.orders.contains { o in !o.state.ended && o.runs.contains { $0.root == tree.path } } == true
        case .part(let link):
            return SplitStore.shared.split(link.room, link.split)?.parts.first { $0.n == link.n }.map { $0.live || !$0.ended } == true
        }
    }

    // A source's main project, copy and owned files.
    private func place(_ source: Source) -> (ProjectBinding, SubWork.Tree, [String])? {
        guard let host, let rooms else { return nil }
        switch source {
        case .order(let coordinator, let id, let runID):
            guard let project = rooms.project(coordinator: coordinator), let run = rooms.store(coordinator: coordinator)?.book.order(id)?.runs.first(where: { $0.id == runID }),
                  let seat = run.seat, let tree = host.conversations.first(where: { $0.id == seat })?.seatOf?.tree, tree.path == run.root else { return nil }
            return (project, tree, [])
        case .part(let link):
            guard let split = SplitStore.shared.split(link.room, link.split), let part = split.parts.first(where: { $0.n == link.n }), let tree = part.tree,
                  let project = host.conversations.first(where: { $0.id == link.room })?.workspace?.project.flatMap({ $0.root == split.repo ? $0 : nil }) ?? (try? ProjectProcess.inspect(split.repo)) else { return nil }
            return (project, tree, part.owned)
        }
    }
}

// A copy the app left for the user (CopyAutoMerge.held): one inbox row with Merge.
struct CopyWaiting: Equatable {
    let source: CopyAutoMerge.Source
    let room: UUID          // the coordinator chat or the split's main room
    let name: String, why: String, at: Date
    var id: UUID {
        switch source {
        case .order(let coordinator, let id, let run): return Inbox.uuid("copy.\(coordinator.uuidString).\(id).\(run.uuidString)")
        case .part(let link): return Inbox.uuid("copy.\(link.room.uuidString).\(link.split).\(link.n)")
        }
    }
}
