import Foundation
import AILocalization
import AIProjects
import AIRuntime
import AIWorkspace

// Copies the app merges into main by itself (docs/WORKTREES.md "Auto merge"): a copy order's run that ended done
// (OpenRooms.finish) and a sub-room part that reported once its turn ended (SplitScheduler.splitTurnEnded). The app runs
// one fixed sequence, no AI in between: checks, latest main into the copy, the project's `test` in the copy, then the
// merge into main onto the very HEAD it tested with. What is in the way is one of three kinds (CopyHold.Kind): a passing
// block the app waits out (a busy main folder, main moving), up to mainWait; what the copy's AI can fix (conflicts, a test
// that fails again on its rerun), sent back to it in the same copy up to fixLimit times; and what only the user decides,
// the card (`held`), also in the inbox. Its result reaches the coordinator with the order's result (news waits while it
// runs), a split's main room with its join turn. Main thread; Git on one queue, so the app merges one copy at a time (the
// repository's locks still guard against everything else). In line it is marked on the run (inLine): a restart puts it in
// line again at launch, tested from the start (OpenRooms.recover).
final class CopyAutoMerge {
    private weak var host: Discussion?
    private weak var rooms: OpenRooms?
    private let queue = DispatchQueue(label: "AIChat.copyAutoMerge", qos: .utility)
    static var testTimeout: TimeInterval = 2700
    static var fixLimit = 2                     // times a copy goes back to its AI before the user decides
    static var mainWait: TimeInterval = 1800    // the longest a passing block is waited out before the user decides
    static var lockGap: TimeInterval = 5        // a busy main folder is asked again this often
    static var waitGap: TimeInterval = 30       // any other passing block: the whole sequence again after this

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
    private func end(_ path: String) { tokens[path] = nil; waitSince[path] = nil; rooms?.end(path) }
    private var waitSince: [String: Date] = [:]   // a copy waiting out a passing block, since
    // A copy the user pressed Retry or Merge on in the inbox, by copy path: its card stays (locked, with the stage) while the job
    // runs, though a copy being merged is otherwise hidden; what it ended in is shown there (`failures`, InboxDetails.merged).
    private var pressed: [String: CopyWaiting] = [:]
    private var failures: [UUID: String] = [:]   // why the last press ended held, by card id: red on the card until the next press

    // Quitting: every copy in line or testing stops, and its test's child processes die with the token. Nothing is recorded
    // for them (finish), so the next launch's tidy finds them as before.
    func cancelAll() { for token in tokens.values { token.cancel() } }

    // MARK: Triggers

    // A copy order ended. Orders in the merge plan (MergePlan) wait for the rest of their batch; any other copy goes in line
    // as it ends, as before.
    func orderEnded(_ store: OrderStore, _ id: Int) {
        guard enabled, let order = store.book.order(id), order.state.ended else { return }
        if MergePlan.batched(store.book.order(MergePlan.root(id, store.book)) ?? order) { return advance(store, ending: id) }
        let found = jobs(store, id)
        if !found.waits { found.jobs.forEach(start) }
    }

    // Each run of an ended order that finished its work in a copy nobody decided on yet; `waits`: an order still to run in
    // that copy goes on there first (also one continuing this one), and its own end tries again.
    private func jobs(_ store: OrderStore, _ id: Int) -> (jobs: [Job], waits: Bool) {
        guard let host, let rooms, let order = store.book.order(id), order.state.ended,
              let project = rooms.project(coordinator: order.coordinator) else { return ([], false) }
        // The order that went on in another's copy failed or was stopped: that copy goes in line as if it had ended alone,
        // with what the later one left in it.
        if order.state != .done, let before = order.continues { return jobs(store, before) }
        var found: [Job] = [], waits = false
        for run in order.runs where run.state == .done && order.state == .done && run.rejection == nil && run.review == nil && run.held == nil {
            // An urgent order's copy holds the unlanded batch's work: it goes on only once that batch landed whole (the tested copy it
            // stands on is then in main); failed, or landed without its culprit (maybe the order before it), its card stays.
            if let head = store.book.order(MergePlan.root(id, store.book)), let on = head.urgentOn, let b = plan(store).plan.batch(on) {
                let source = Source.order(coordinator: order.coordinator, id: id, run: run.id)
                if b.state == .open || b.state == .testing { waits = true; continue }
                if b.state == .failed || b.dropped != nil {
                    hold(source, L("급한 주문이라 \(MergePlan.name(on))의 임시 사본 위에서 시작했는데, 그 묶음이 \(b.state == .failed ? "실패해서" : "범인을 빼고 들어가서") 이 사본은 main에 없는 작업을 품고 있어요. 자동으로 합치지 않았어요: 카드에서 확인해 주세요.",
                                   "This urgent order started on the temporary copy of \(MergePlan.name(on)), which \(b.state == .failed ? "failed" : "landed without its culprit"), so this copy holds work that is not in main. It was not merged automatically: check the card."))
                    plan(store).update { $0.add(L("\(RoomOrder.tag(id)) 급한 주문 · \(MergePlan.name(on))이 온전히 들어가지 않아 카드로 남음", "\(RoomOrder.tag(id)) urgent · \(MergePlan.name(on)) did not land whole; its card stays"), now: Self.clock()) }
                    continue
                }
            }
            guard let root = run.root, let branch = run.branch, !working(root),
                  let tree = run.seat.flatMap({ seat in host.conversations.first { $0.id == seat } })?.seatOf?.tree,
                  tree.path == root, tree.branch == branch else { continue }
            let same = store.book.orders.flatMap(\.runs).filter { $0.root == root }
            if store.book.orders.contains(where: { o in !o.state.ended && (o.runs.contains { $0.root == root } || o.place == .of(id) || o.continues == id || o.place == .own && o.room == order.room) }) { waits = true; continue }
            let source = Source.order(coordinator: order.coordinator, id: id, run: run.id)
            if same.contains(where: { $0.review == .requested }) {
                hold(source, L("수정 요청한 사본이라 자동으로 합치지 않았어요.", "Changes were requested on this copy, so it was not merged automatically.")); continue
            }
            guard host.conversation(order.coordinator).workspace?.isFullAuto == true else {
                hold(source, Self.notFullAuto); continue
            }
            found.append(Job(source: source, project: project, tree: tree, owned: [], retried: same.reduce(0) { $0 + $1.fixCount } >= Self.fixLimit))
        }
        return (found, waits)
    }

    // MARK: Batches (MergePlan)

    private var plans: [String: MergePlanStore] = [:]
    private var batchOf: [String: (project: String, batch: Int)] = [:]   // a one-copy batch's job, by copy path
    private var watched: Set<String> = []
    static var watchGap: TimeInterval = 60
    static var clock: () -> Date = Date.init   // a test moves it

    // The project's plan, read once per launch: a test that was running then was cut.
    func plan(_ store: OrderStore) -> MergePlanStore {
        if let plan = plans[store.project] { return plan }
        let plan = MergePlanStore(folder: store.folder)
        plan.update { $0.restarted(now: Self.clock()) }
        plans[store.project] = plan
        return plan
    }

    // The plan again with the orders as they are; each chain whose last order ended is ready (or leaves, with nothing to
    // merge); a batch whose chains all are closes. One copy: merged as before (start). Several: startBatch.
    private func advance(_ store: OrderStore, ending: Int? = nil) {
        guard enabled else { return }
        let plans = plan(store), now = Self.clock(), book = store.book
        plans.update { $0.sync(book, now: now, ending: ending) }
        // Not in an open batch (its batch is closed already): in line alone, as before.
        if let ending, plans.plan.open(MergePlan.root(ending, book)) == nil {
            let found = jobs(store, ending)
            if !found.waits { found.jobs.forEach(start) }
        }
        var found: [Int: [Job]] = [:]
        for batch in plans.plan.batches where batch.state == .open {
            for chain in batch.chains {
                guard let first = chain.first, let last = chain.last, book.order(last)?.state.ended == true else { plans.update { $0.unready(chain.first ?? 0) }; continue }
                let ended = jobs(store, last)
                if ended.waits { plans.update { $0.unready(first) } }
                else if ended.jobs.isEmpty { plans.update { $0.leave(first, now: now) } }
                else { found[first] = ended.jobs; plans.update { $0.ready(first) } }
            }
        }
        for batch in plans.plan.batches where plans.plan.closable(batch) {
            let all = batch.chains.flatMap { found[$0[0]] ?? [] }
            if all.count == 1 {
                plans.update { $0.close(batch.id, branch: nil, now: now) }
                batchOf[all[0].tree.path] = (store.project, batch.id)
                start(all[0])
            } else { startBatch(store, batch, all) }
        }
        watch(store)
    }

    // Rule 4 (test-flow plan, 2): a serial order whose order before it sits in a batch already being tested cannot go on in that
    // copy. It waits for the batch to land (batchSettled starts it again: a new copy of the latest main, which then has it) or,
    // when urgent, starts on a copy of the batch's temporary copy. A batch that failed is no reason to wait: as for any failed one.
    func closedBatch(_ store: OrderStore, _ order: RoomOrder) -> (batch: MergeBatch, x: Int)? {
        guard enabled, order.place == .copy, order.round == 1, order.byApp != true else { return nil }
        for id in order.after {
            guard let x = store.book.order(id), x.state == .done, MergePlan.batched(x), let batch = plan(store).plan.testing(id) else { continue }
            return (batch, id)
        }
        return nil
    }
    // The branch an urgent order starts from: the batch's temporary copy, or the copy itself when the batch is one copy tested in
    // place. nil: the branch does not exist yet (the batch is closed before its temporary copy is made).
    func urgentBase(_ store: OrderStore, _ order: RoomOrder, _ closed: (batch: MergeBatch, x: Int)) -> String? {
        guard let branch = closed.batch.tempBranch ?? store.book.order(closed.x)?.runs.first?.branch, let root = rooms?.project(coordinator: order.coordinator)?.root,
              (try? ProjectProcess.git(["rev-parse", "--verify", "-q", "refs/heads/" + branch], root: root)) != nil else { return nil }
        return branch
    }
    private var noted: Set<Int> = []
    func noteWait(_ store: OrderStore, _ order: RoomOrder, _ closed: (batch: MergeBatch, x: Int)) {
        guard noted.insert(order.id).inserted else { return }
        plan(store).update { $0.add(L("\(RoomOrder.tag(order.id)): \(RoomOrder.tag(closed.x)) 묶음이 닫혀 merge 후 새 사본에서 시작", "\(RoomOrder.tag(order.id)): \(RoomOrder.tag(closed.x))'s batch is closed; starts from a new copy after it merges"), now: Self.clock()) }
    }
    func noteUrgent(_ store: OrderStore, _ order: RoomOrder, _ closed: (batch: MergeBatch, x: Int)) {
        plan(store).update { $0.add(L("\(RoomOrder.tag(order.id)): 급함 · \(RoomOrder.tag(closed.x)) 묶음(\(MergePlan.name(closed.batch.id)))의 임시 사본 위에서 바로 시작", "\(RoomOrder.tag(order.id)): urgent · starts now on the temporary copy of \(RoomOrder.tag(closed.x))'s batch (\(MergePlan.name(closed.batch.id)))"), now: Self.clock()) }
    }

    // A batch waiting for a slow copy with others ready: checked again every watchGap, as its end moves with the time.
    private func watch(_ store: OrderStore) {
        let key = store.project
        guard !watched.contains(key), plan(store).plan.batches.contains(where: { $0.state == .open && !$0.ready.isEmpty }) else { return }
        watched.insert(key)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.watchGap) { [weak self] in self?.watched.remove(key); self?.advance(store) }
    }

    private static func nothingNew(_ name: String) -> String { L("\(name) 새로 합칠 것 없음 (이미 main에)", "\(name) had nothing new (already in main)") }

    // Every copy of the batch in line at once, tested together in one temporary copy (batchSteps).
    private func startBatch(_ store: OrderStore, _ batch: MergeBatch, _ jobs: [Job]) {
        let token = DebateCancellation(), split = "batch\(batch.id)-" + UUID().uuidString.prefix(8).lowercased()
        plan(store).update { $0.close(batch.id, branch: "sub/\(split)/1", now: Self.clock()) }
        let shown = jobs.map { job -> MergeProgress? in tokens[job.tree.path] = token; return begin(job.source, job.project, job.tree) }
        let labels = jobs.map { job -> String in
            guard case .order(_, let id, _) = job.source else { return "?" }
            return MergePlan.label(batch.chains.first { $0.contains(id) } ?? [id])
        }
        runBatch(store, batch.id, jobs, labels, split: split, token: token, shown: shown)
    }
    private func runBatch(_ store: OrderStore, _ batch: Int, _ jobs: [Job], _ labels: [String], split: String, token: DebateCancellation, shown: [MergeProgress?]) {
        if token.isCancelled { return jobs.forEach { end($0.tree.path) } }
        if host?.updateInstalling() == true {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.installingWait) { [weak self] in self?.runBatch(store, batch, jobs, labels, split: split, token: token, shown: shown) }
            return
        }
        let paths = jobs.map(\.tree.path)
        let report: (MergeProgress.Update) -> Void = { [weak self] update in
            if case .test(let event) = update { shown.forEach { $0?.feed(event) }; return }
            DispatchQueue.main.async { for path in paths { self?.rooms?.report(path, update) } }
        }
        // Each step of a failure goes into the plan as it happens (the main queue keeps their order, finishBatch comes after).
        let note: (String) -> Void = { [weak self] text in
            DispatchQueue.main.async { guard let self, !token.isCancelled else { return }; self.plan(store).update { $0.add(text, now: Self.clock()) } }
        }
        // Its temporary copy exists: an urgent order that waited for it starts now.
        let made: () -> Void = { [weak self] in DispatchQueue.main.async { guard let self, !token.isCancelled else { return }; self.rooms?.startReady(store) } }
        queue.async { [weak self] in
            let run = token.isCancelled ? BatchRun() : Self.batchSteps(jobs, split: split, labels: labels, token: token, report: report, note: note, tempMade: made)
            DispatchQueue.main.async { self?.finishBatch(store, batch, jobs, labels, run, token: token) }
        }
    }

    // What a batch's test did, by job index: `tested` merged into its temporary copy, `members` into the copy that was tested
    // last (their merge commit there, which Undo takes back alone once it is in main), `alone` conflicted with those before it
    // and go in line by themselves after, `held` cannot go (their card's reason). `outcome`: the last tested copy's own steps.
    // A failure that its rerun confirmed names `failed` and, when found, the `culprit`, left out of `members`.
    struct BatchRun: Equatable {
        enum Found: Equatable { case files, split }
        var outcome = Outcome.nothing
        var members: [Int: String] = [:], alone: [Int] = [], held: [Int: String] = [:]
        var tested: [Int] = [], failed: [String] = [], culprit: Int?, found: Found?
        var nothing: [Int] = []   // nothing new: already in main
    }

    // Off the main thread. A temporary copy from the latest main (`split`, n 1), each copy merged into it in order, then the
    // same steps as one copy (steps: main again, the full test once, the failed tests' rerun, the merge into main onto the
    // HEAD it tested). Tests that fail again on their rerun: the copy that broke them (culprit) is left out and the others are
    // tested once more without it (test-flow plan, principle 5). Anything but merged removes the temporary copies; merged,
    // the landed one goes with the tidy after the push. `labels`: each job's chain in the plan's lines (`note`).
    static func batchSteps(_ jobs: [Job], split: String, labels: [String] = [], token: DebateCancellation? = nil,
                           report: ((MergeProgress.Update) -> Void)? = nil, note: ((String) -> Void)? = nil, tempMade: (() -> Void)? = nil) -> BatchRun {
        var run = BatchRun()
        guard let project = jobs.first?.project else { return run }
        func label(_ i: Int) -> String { i < labels.count ? labels[i] : "#\(i + 1)" }
        func names(_ some: [Int]) -> String { some.map(label).joined(separator: ", ") }
        report?(.phase(.checking))
        if let why = SubWork.untestable(project) { for i in jobs.indices { run.held[i] = why }; return run }
        var take: [Int] = []
        for (i, job) in jobs.enumerated() {
            do {
                let review = try SubWork.review(project, job.tree)
                if review.dirty { run.held[i] = L("사본에 커밋하지 않은 변경이 있어요.", "The copy has uncommitted changes.") }
                else if !review.commits.isEmpty { take.append(i) } else { run.nothing.append(i) }
            } catch { run.held[i] = error.localizedDescription }
        }
        if take.isEmpty { return run }
        // A new temporary copy (number n of `split`) from the latest main with the copies `some` merged in, in order: their merge
        // commits, or the copies that conflicted (`conflicted`) / could not be merged for another reason (`broken`).
        func copy(_ n: Int, _ some: [Int]) throws -> (tree: SubWork.Tree, merged: [Int: String], conflicted: [Int], broken: [Int: String]) {
            let temp = try SubWork.create(project, split: split, n: n, allowDirty: true, token: token)
            func git(_ args: [String]) throws -> String { try ProjectProcess.git(["-c", "core.quotePath=false"] + args, root: temp.path, token: token, timeout: 300) }
            var merged: [Int: String] = [:], conflicted: [Int] = [], broken: [Int: String] = [:]
            for i in some {
                let branch = jobs[i].tree.branch
                do {
                    _ = try git(["merge", "--no-ff", "--no-edit", "-m", "Merge \(branch) into \(temp.branch)", "refs/heads/" + branch])
                    merged[i] = try git(["rev-parse", "HEAD"])
                } catch {
                    let conflicts = (try? git(["diff", "--name-only", "--diff-filter=U"])) ?? ""
                    _ = try? git(["merge", "--abort"])
                    if conflicts.isEmpty { broken[i] = error.localizedDescription } else { conflicted.append(i) }
                }
            }
            return (temp, merged, conflicted, broken)
        }
        func test(_ temp: SubWork.Tree, _ members: [Int: String], failed: inout [String]) -> Outcome {
            guard let lead = members.keys.min() else { return .nothing }
            let outcome = steps(Job(source: jobs[lead].source, project: project, tree: temp, owned: [], retried: true), token: token, report: report, note: note, failed: &failed)
            if case .merged = outcome {} else { _ = try? SubWork.discard(project, temp) }
            return outcome
        }
        report?(.phase(.takingMain))
        let first: (tree: SubWork.Tree, merged: [Int: String], conflicted: [Int], broken: [Int: String])
        do { first = try copy(1, take) } catch { for i in take { run.held[i] = error.localizedDescription }; return run }
        tempMade?()
        (run.members, run.alone, run.tested) = (first.merged, first.conflicted, first.merged.keys.sorted())
        run.held.merge(first.broken) { a, _ in a }
        if run.members.isEmpty { _ = try? SubWork.discard(project, first.tree); return run }
        var failed: [String] = []
        run.outcome = test(first.tree, run.members, failed: &failed)
        guard case .held = run.outcome, !failed.isEmpty, run.tested.count > 1, token?.isCancelled != true else { return run }
        run.failed = failed
        let list = failed.joined(separator: ", ")
        note?(L("\(list) 재실행도 실패 · 범인 찾는 중", "\(list) failed again · looking for the culprit"))

        // The guess: the copies whose changed files need a failed test (tools/test_map.txt); exactly one is the culprit.
        let matching = run.tested.filter { i in
            guard let files = try? SubWork.outside(project, jobs[i].tree, owned: []) else { return true }
            return affected(files, root: project.root).map { !$0.isDisjoint(with: failed) } ?? true
        }
        var n = 1, culprit: Int?
        if matching.count == 1 {
            culprit = matching[0]; run.found = .files
            note?(L("범인 추정 \(label(matching[0])) (변경 파일 일치)", "culprit guess \(label(matching[0])) (changed files match)"))
        } else {
            // None or several: halves (of those that match, when several do) on the latest main, only the failed tests each time,
            // until one copy is left. The half not run is known from the one that was: at most 2 runs for 4 copies.
            note?(matching.isEmpty ? L("변경 파일이 일치하는 사본 없음 · 나눠서 테스트", "no copy's changed files match · splitting")
                                   : L("변경 파일 일치 \(matching.count)개: \(names(matching)) · 나눠서 테스트", "changed files match \(matching.count): \(names(matching)) · splitting"))
            var pool = matching.isEmpty ? run.tested : matching, runs = 0
            while pool.count > 1, token?.isCancelled != true {
                let half = Array(pool.prefix(pool.count / 2))
                n += 1; runs += 1
                guard let probe = try? copy(n, half) else { break }
                defer { _ = try? SubWork.discard(project, probe.tree) }
                guard probe.merged.count == half.count,
                      let again = runOnly(failed, project, probe.tree, token: token, report: report, stage: L("범인 찾기: \(names(half))", "Finding the culprit: \(names(half))"), timeout: rerunTimeout) else { break }
                note?(again.ok ? L("\(names(half))만 넣고 \(list) 통과", "\(list) passed with only \(names(half))") : L("\(names(half))만 넣고 \(list) 실패", "\(list) failed with only \(names(half))"))
                pool = again.ok ? Array(pool.dropFirst(half.count)) : half
            }
            if pool.count == 1, token?.isCancelled != true {
                culprit = pool[0]; run.found = .split
                note?(L("범인 \(label(pool[0])) (나눠서 \(runs)회 실행)", "culprit \(label(pool[0])) (split, \(runs) runs)"))
            }
        }
        guard let culprit, token?.isCancelled != true else {
            note?(L("범인을 찾지 못함 · 모두 카드로 남음", "culprit not found · every copy keeps its card"))
            return run
        }
        run.culprit = culprit

        // The rest without it: a new copy of the latest main, one full test; failing again stops there (no second hunt).
        let rest = run.tested.filter { $0 != culprit }
        note?(L("\(label(culprit)) 빼고 merge · 전체 테스트 1회: \(names(rest))", "merging without \(label(culprit)) · one full test: \(names(rest))"))
        report?(.phase(.takingMain))
        let second: (tree: SubWork.Tree, merged: [Int: String], conflicted: [Int], broken: [Int: String])
        do { second = try copy(n + 1, rest) } catch { run.outcome = .held(error.localizedDescription); return run }
        guard second.merged.count == rest.count else {
            _ = try? SubWork.discard(project, second.tree)
            run.outcome = .held(L("범인을 뺀 나머지를 다시 합치지 못했어요.", "The rest could not be merged again without the culprit.")); return run
        }
        var again: [String] = []
        run.members = second.merged
        run.outcome = test(second.tree, second.merged, failed: &again)
        return run
    }

    private func finishBatch(_ store: OrderStore, _ batch: Int, _ jobs: [Job], _ labels: [String], _ run: BatchRun, token: DebateCancellation) {
        let landed: Bool = { if case .merged = run.outcome { return true }; return false }()
        for (i, job) in jobs.enumerated() {
            let kept = run.held[i] != nil || i == run.culprit || (run.tested.contains(i) && !landed)
            rooms?.report(job.tree.path, .phase(kept ? .held : .done))
            end(job.tree.path)
        }
        if token.isCancelled { return }   // the app is quitting: the cut test is no result (restarted marks the batch)
        let plans = plan(store), now = Self.clock(), name = MergePlan.name(batch)
        let culprit = run.culprit.map { $0 < labels.count ? labels[$0] : "#\($0 + 1)" }
        switch run.outcome {
        case .merged(let sha):
            for (i, member) in run.members { record(jobs[i].source, tree: jobs[i].tree, .autoMerged(member)) }
            guard let c = run.culprit, let culprit else {
                plans.update { $0.settle(batch, merged: true, now: now, L("\(name) main에 들어감 (\(sha.prefix(7)))", "\(name) landed in main (\(sha.prefix(7)))")) }
                break
            }
            let chain = { () -> [Int] in if case .order(_, let id, _) = jobs[c].source { return plans.plan.batch(batch)?.chains.first { $0.contains(id) } ?? [id] }; return [] }()
            plans.update { $0.settle(batch, merged: true, now: now, dropped: chain, L("\(name) \(culprit) 빼고 main에 들어감 (\(sha.prefix(7)))", "\(name) landed in main without \(culprit) (\(sha.prefix(7)))")) }
            // The culprit goes back to its AI with the failed tests, as a conflict does; sent back fixLimit times already, the user decides.
            let list = run.failed.joined(separator: ", "), used = fixes(jobs[c].source)
            let why = (run.found == .files ? L("함께 테스트한 묶음에서 이 사본의 변경 파일이 실패한 테스트와 맞아 빠졌어요: ", "Left out of the batch it was tested in: its changed files match the failed tests: ")
                                           : L("함께 테스트한 묶음을 나눠 테스트해 보니 이 사본이 테스트를 깨뜨려 빠졌어요: ", "Left out of the batch it was tested in: testing the batch in halves found this copy breaks the tests: ")) + list
            let sent = used < Self.fixLimit && sendBack(jobs[c], Self.testAsk(run.failed))
            hold(jobs[c].source, sent ? CopyHold(.fix, why, attempts: used + 1) : CopyHold(.user, why, attempts: used))
            plans.update { $0.add(sent ? L("\(culprit) 카드로 남음 · 같은 AI에게 수정 주문 (\(list))", "\(culprit) keeps its card · sent back to its AI (\(list))")
                                       : L("\(culprit) 카드로 남음 (\(list))", "\(culprit) keeps its card (\(list))"), now: now) }
        case .held(let why):
            for i in run.tested { hold(jobs[i].source, L("함께 테스트한 묶음이 멈췄어요: ", "The batch it was tested in stopped: ") + why) }
            plans.update { $0.settle(batch, merged: false, now: now, culprit.map { L("\(name) \($0) 빼고도 실패 · 모두 카드로 남음 (범인 다시 찾지 않음)", "\(name) failed without \($0) too · every copy keeps its card (no second hunt)") }
                                     ?? L("\(name) 실패 · 아무것도 들어가지 않음", "\(name) failed · nothing landed")) }
        case .nothing, .sendBack:
            let some = !run.alone.isEmpty || !run.held.isEmpty
            plans.update { $0.settle(batch, merged: !some, now: now, some ? L("\(name) 실패 · 아무것도 들어가지 않음", "\(name) failed · nothing landed") : Self.nothingNew(name)) }
        }
        for (i, why) in run.held { hold(jobs[i].source, why) }
        for i in run.nothing { record(jobs[i].source, tree: jobs[i].tree, .alreadyInMain) }
        for i in run.alone {
            if case .order(_, let id, _) = jobs[i].source { plans.update { $0.noteConflict(batch, $0.batch(batch)?.chains.first { $0.contains(id) } ?? [id], now: now) } }
            start(jobs[i])   // its own steps take the new main in: conflicts go back to its AI as before
        }
        for (i, job) in jobs.enumerated() where !run.alone.contains(i) { tell(job.source) }
        settled(store)
    }
    // A batch left testing: the orders that waited for it (closedBatch) look again, and the urgent ones ended on its temporary copy.
    private func settled(_ store: OrderStore) {
        advance(store)
        rooms?.startReady(store)
    }

    // The tests a copy's changed files need, as tools/affected_tests.py picks them from main's tools/test_map.txt; nil: all, or
    // not known. The script itself when main has it (only its `test`, `contract` and `stage` lines count); else the map's own
    // lines (a module's .swift files under its folder's line, any other path by its own; a path not listed: all).
    static func affected(_ files: [String], root: String) -> Set<String>? {
        if files.isEmpty { return [] }
        if FileManager.default.fileExists(atPath: root + "/tools/affected_tests.py") {
            guard let reply = try? ProjectProcess.run("/usr/bin/python3", ["-B", "tools/affected_tests.py", "pick"] + files, cwd: root, guarded: true),
                  reply.status == 0 else { return nil }
            var tests = Set<String>()
            for line in reply.output.split(separator: "\n") {
                let words = line.split(separator: " ")
                guard words.count == 2, ["test", "contract", "stage"].contains(String(words[0])) else { return nil }   // ALL, or not the script's lines
                tests.insert(String(words[1]))
            }
            return tests
        }
        guard let map = try? String(contentsOfFile: root + "/tools/test_map.txt", encoding: .utf8) else { return nil }
        var lines: [String: [String]] = [:]
        for line in map.split(separator: "\n") where !line.hasPrefix("#") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            if parts.count == 2 { lines[String(parts[0])] = parts[1].split(separator: " ").map(String.init) }
        }
        var tests = Set<String>()
        for file in files {
            let module = file.hasSuffix(".swift") ? file.range(of: "^app/modules/[A-Za-z0-9_]+/", options: .regularExpression).map { String(file[$0]) } : nil
            guard let names = lines[module ?? file], let head = names.first, head != "ALL" else { return nil }
            tests.formUnion(names)
        }
        return tests
    }

    // A sub-room reported and its turn ended.
    func partReported(_ link: SubRoomLink) {
        guard enabled, let host, let split = SplitStore.shared.split(link.room, link.split),
              let part = split.parts.first(where: { $0.n == link.n }), part.state == .reported, !part.live, !part.removed,
              part.review == nil, part.held == nil, let tree = part.tree, !working(tree.path) else { return }
        let main = host.conversations.first { $0.id == split.room }
        guard let project = main?.workspace?.project.flatMap({ $0.root == split.repo ? $0 : nil }) ?? (try? ProjectProcess.inspect(split.repo)) else { return }
        guard main?.workspace?.isFullAuto == true else { return hold(.part(link), Self.notFullAuto) }
        start(Job(source: .part(link), project: project, tree: tree, owned: part.owned, retried: part.fixCount >= Self.fixLimit))
    }

    // Its test runs the copy's own code outside the AI's sandbox, which a chat not in full auto asks for on a card.
    static let notFullAuto = L("완전 자동이 아니라 사본의 테스트를 자동으로 돌리지 않았어요.", "Not in full auto, so the copy's test did not run by itself.")

    // MARK: The sequence

    // Counted from the moment it is in line (OpenRooms.mergeJobs), so an update cannot swap in between.
    private func start(_ job: Job) {
        let token = DebateCancellation()
        tokens[job.tree.path] = token
        lined(job.source, tree: job.tree, true)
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
        var failed: [String] = []
        return steps(job, token: token, report: report, note: nil, failed: &failed)
    }
    // `failed`: the tests that failed again on their rerun (a batch looks for the copy that broke them); `note`: the plan's lines.
    private static func steps(_ job: Job, token: DebateCancellation?, report: ((MergeProgress.Update) -> Void)?, note: ((String) -> Void)?,
                              failed: inout [String]) -> Outcome {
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
                    let list = names.joined(separator: ", ")
                    note?(L("실패 \(list) · 재실행 중", "failed \(list) · rerunning"))
                    guard let again = runOnly(names, project, tree, token: token, report: report, stage: L("실패한 테스트 다시 실행", "Rerunning failed tests"), timeout: rerunTimeout), again.ok else {
                        failed = names
                        return .held(L("테스트가 실패했어요. 실패한 테스트만 다시 실행해도 실패했어요: ", "The test failed, and failed again when only the failed tests were rerun: ") + names.joined(separator: ", ") + "\n" + tail)
                    }
                    for name in names { flakyRecorder(tree.path, name, "passed on automatic rerun") }
                    note?(L("\(list) 재실행 통과 · flaky로 기록", "\(list) passed on rerun · noted flaky"))
                    // The failure stopped the run: tests that never finished passing in it never ran (or not to the end). One more run for them.
                    if let why = unfinished(names, trace, project, tree, token: token, report: report) { return .held(why) }
                case .passed: break
                }
                report?(.phase(.merging))
                let free = L("main이 비면 합칠게요", "Will merge when main is free")
                if let sha = try SubWork.mergeTested(project, tree, tip: tip, main: main, owned: job.owned, strict: !job.owned.isEmpty, wait: mainWait, every: lockGap,
                                                     token: token, waiting: { report?(.waiting(free)) }) { return .merged(sha) }
                report?(.waiting(nil))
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
        if !token.isCancelled, case .held(let why) = outcome, CopyHold.kind(why) == .wait, again(job, token, why) { return }
        // The last phase stays in the job for whoever still holds it (a conflict sent back already said so).
        switch outcome {
        case .merged, .nothing: rooms?.report(job.tree.path, .phase(.done))
        case .held: rooms?.report(job.tree.path, .phase(.held))
        case .sendBack: break
        }
        let shown = rooms?.mergeJobs[job.tree.path], since = waitSince[job.tree.path]
        end(job.tree.path)
        if token.isCancelled { return }   // the app is quitting: the cut test is no result, and inLine stays for the next launch
        lined(job.source, tree: job.tree, false)
        var pressedNote: (text: String, failed: Bool)?
        let pressedCard = pressed.removeValue(forKey: job.tree.path)
        defer { if let pressedCard { pressedEnded(pressedCard, job, outcome, pressedNote) } }
        if let (project, batch) = batchOf.removeValue(forKey: job.tree.path), let plan = plans[project] {
            let name = MergePlan.name(batch), now = Self.clock()
            switch outcome {
            case .merged(let sha): plan.update { $0.settle(batch, merged: true, now: now, L("\(name) main에 들어감 (\(sha.prefix(7)))", "\(name) landed in main (\(sha.prefix(7)))")) }
            case .sendBack: plan.update { $0.settle(batch, merged: false, now: now, L("\(name) 충돌 · 같은 AI에게 돌려보냄", "\(name) conflicted · sent back to its AI")) }
            case .nothing: plan.update { $0.settle(batch, merged: true, now: now, Self.nothingNew(name)) }
            case .held: plan.update { $0.settle(batch, merged: false, now: now, L("\(name) 실패 · 아무것도 들어가지 않음", "\(name) failed · nothing landed")) }
            }
            if case .order(let coordinator, _, _) = job.source, let store = rooms?.store(coordinator: coordinator) { settled(store) }
        }
        switch outcome {
        case .merged(let sha): record(job.source, tree: job.tree, .autoMerged(sha))
        case .held(let why):
            if settle(job, why, waited: since) { shown?.set(.sentBack); pressedNote = (L("같은 AI에게 고치라고 돌려보냈어요. 끝나면 앱이 다시 합쳐요.", "Sent back to its AI to fix; the app merges again when it ends."), false); return }   // the fix's end tries again, and is told then
            pressedNote = (why, true)
        case .sendBack(let conflicts):
            if sendBack(job, Self.conflictAsk(conflicts), conflicts: conflicts) { pressedNote = (L("충돌을 같은 AI에게 돌려보냈어요.", "Conflicts sent back to its AI."), false); return }
            shown?.set(.held)   // it could not be sent: the card says held, not "sent back"
            hold(job.source, CopyHold(.fix, L("충돌 파일: ", "Conflicting files: ") + conflicts.joined(separator: ", "), attempts: fixes(job.source)))
        case .nothing: record(job.source, tree: job.tree, .alreadyInMain)   // not a failure: the card closes
        }
        tell(job.source)
    }

    // A passing block (CopyHold.Kind.wait): still in line, the whole sequence again after waitGap, until mainWait after the first.
    private func again(_ job: Job, _ token: DebateCancellation, _ why: String) -> Bool {
        let path = job.tree.path, now = Self.clock(), since = waitSince[path] ?? now
        guard now.timeIntervalSince(since) < Self.mainWait, let progress = rooms?.mergeJobs[path] else { return false }
        waitSince[path] = since
        rooms?.report(path, .phase(.queued(position: 1)))
        rooms?.report(path, .waiting(L("잠깐 막혀서 곧 다시 해요: ", "Blocked for now, trying again soon: ") + OpenRoomBrief.line(why, 200)))
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.waitGap) { [weak self] in self?.enqueue(job, token, progress) }
        return true
    }

    // What a held sequence leaves (CopyHold.kind): a passing block that outlasted mainWait is the user's; what an AI can fix goes
    // back to the copy's AI (or, on main's side, to the coordinator) until fixLimit, then is the user's too. true: sent back.
    private func settle(_ job: Job, _ why: String, waited since: Date?) -> Bool {
        switch CopyHold.kind(why) {
        case .wait:
            let minutes = max(1, Int(((since.map { Self.clock().timeIntervalSince($0) } ?? Self.mainWait) / 60).rounded()))
            hold(job.source, CopyHold(.user, L("\(minutes)분 기다려도 막혀 있어요: ", "Still blocked after \(minutes) min: ") + why))
        case .fix:
            let used = fixes(job.source)
            guard used < Self.fixLimit else {
                hold(job.source, CopyHold(.user, used == 0 ? why : L("같은 AI에게 \(used)번 고치게 했지만 그대로예요: ", "Still so after \(used) fixes by its AI: ") + why, attempts: used))
                return false
            }
            if !CopyHold.mainSide(why), sendBack(job, Self.fixAsk(why)) { return true }
            counted(job.source)   // the coordinator's turn: its fix and copy_retry count as one
            hold(job.source, CopyHold(.fix, why, attempts: used + 1))
        case .user: hold(job.source, CopyHold(.user, why))
        }
        return false
    }

    // MARK: Records

    private func record(_ source: Source, tree: SubWork.Tree, _ decision: CopyDecision) {
        guard let host else { return }
        try? CopyReviewRecord(discussion: host).record(decision, for: Self.target(source, tree: tree))
    }
    static func target(_ source: Source, tree: SubWork.Tree) -> DiffTarget {
        switch source {
        case .order(let coordinator, let id, let run):
            return DiffTarget(root: tree.path, source: .orderRun(base: tree.base), label: RoomOrder.tag(id), order: .init(coordinator: coordinator, id: id, run: run))
        case .part(let link): return .copy(tree, sub: link)
        }
    }

    // A reason with no kind of its own (the checks before the sequence, a batch that stopped) is the user's.
    private func hold(_ source: Source, _ why: String) { hold(source, CopyHold(.user, why)) }
    private func hold(_ source: Source, _ held: CopyHold) {
        var held = held
        held.why = String(held.why.prefix(2000))
        switch source {
        case .order(let coordinator, let id, let run):
            try? rooms?.store(coordinator: coordinator)?.update { book in
                guard let i = book.orders.firstIndex(where: { $0.id == id }), let j = book.orders[i].runs.firstIndex(where: { $0.id == run }) else { return }
                book.orders[i].runs[j].held = held
            }
        case .part(let link): SplitStore.shared.changePart(link) { $0.held = held }
        }
    }

    // The copy's fixes so far: every run in that copy (an order's fix is a new order there), or the part's own.
    private func fixes(_ source: Source) -> Int {
        switch source {
        case .order(let coordinator, let id, _):
            guard let book = rooms?.store(coordinator: coordinator)?.book, let root = book.order(id)?.runs.first?.root else { return 0 }
            return book.orders.flatMap(\.runs).filter { $0.root == root }.reduce(0) { $0 + $1.fixCount }
        case .part(let link): return SplitStore.shared.split(link.room, link.split)?.parts.first { $0.n == link.n }?.fixCount ?? 0
        }
    }
    private func counted(_ source: Source) {
        switch source {
        case .order(let coordinator, let id, let runID):
            try? rooms?.store(coordinator: coordinator)?.update { book in
                guard let i = book.orders.firstIndex(where: { $0.id == id }), let j = book.orders[i].runs.firstIndex(where: { $0.id == runID }) else { return }
                book.orders[i].runs[j].fixes = book.orders[i].runs[j].fixCount + 1
            }
        case .part(let link): SplitStore.shared.changePart(link) { $0.fixes = $0.fixCount + 1 }
        }
    }

    // In line (start) or out of it (finish): an order's run carries it for a restart, and going in line clears the holds of
    // every run in that copy (a part's own), so an old card does not stay beside the new try.
    private func lined(_ source: Source, tree: SubWork.Tree, _ inLine: Bool) {
        switch source {
        case .order(let coordinator, let id, let runID):
            try? rooms?.store(coordinator: coordinator)?.update { book in
                for i in book.orders.indices {
                    for j in book.orders[i].runs.indices where book.orders[i].runs[j].root == tree.path {
                        if inLine { book.orders[i].runs[j].held = nil }
                        if book.orders[i].id == id && book.orders[i].runs[j].id == runID { book.orders[i].runs[j].inLine = inLine ? Self.clock() : nil }
                    }
                }
            }
        case .part(let link): if inLine { SplitStore.shared.changePart(link) { $0.held = nil } }
        }
    }

    static func conflictAsk(_ conflicts: [String]) -> String {
        L("[AI Illuminati] 최신 main을 사본에 넣었더니 충돌이 났어요: ", "[AI Illuminati] Merging the latest main into your copy left conflicts in: ")
            + conflicts.joined(separator: ", ")
            + L(". 충돌을 풀고 git_commit으로 커밋해 주세요. 앱이 테스트한 뒤 다시 자동으로 합쳐요. main에 직접 합치지 마세요.",
                ". Resolve them and commit with git_commit. The app tests the copy and merges it again by itself; do not merge into main yourself.")
    }
    // A batch's culprit (batchSteps): the tests its copy broke, rerun alone.
    static func testAsk(_ failed: [String]) -> String {
        L("[AI Illuminati] 다른 사본들과 함께 테스트했더니 이 사본의 변경 때문에 테스트가 실패했어요 (다시 실행해도 실패): ", "[AI Illuminati] Tested together with other copies, your copy's changes make these tests fail (also when rerun): ")
            + failed.joined(separator: ", ")
            + L(". AI_ILLUMINATI_TEST_ONLY로 그 테스트를 돌려 고치고 git_commit으로 커밋해 주세요. 앱이 테스트한 뒤 다시 자동으로 합쳐요. main에 직접 합치지 마세요.",
                ". Run them with AI_ILLUMINATI_TEST_ONLY, fix them and commit with git_commit. The app tests the copy and merges it again by itself; do not merge into main yourself.")
    }
    // What else the copy's AI can fix (a test that failed again on its rerun, uncommitted changes, files outside its part).
    static func fixAsk(_ why: String) -> String {
        L("[AI Illuminati] 사본을 main에 자동으로 합치지 못했어요: ", "[AI Illuminati] The app could not merge your copy into main: ")
            + String(why.prefix(3000))
            + L("\n이 사본에서 고치고 (테스트라면 AI_ILLUMINATI_TEST_ONLY로 그 테스트만 돌려 확인) git_commit으로 커밋해 주세요. 앱이 처음부터 다시 테스트한 뒤 자동으로 합쳐요. main에 직접 합치지 마세요.",
                "\nFix it in this copy (for a test, check it alone with AI_ILLUMINATI_TEST_ONLY) and commit with git_commit. The app tests the copy again from the start and merges it by itself; do not merge into main yourself.")
    }
    // Conflicts (and a batch's culprit, its failed tests): the copy's AI resolves them in its copy (a sub-room as delegate_resync, an order as a new order in the
    // same copy, given by the app) and its end tries again. false: it could not be sent.
    private func sendBack(_ job: Job, _ ask: String, conflicts: [String] = []) -> Bool {
        guard let host, let rooms else { return false }
        switch job.source {
        case .part(let link):
            guard let split = SplitStore.shared.split(link.room, link.split), let part = split.parts.first(where: { $0.n == link.n }),
                  host.conversations.contains(where: { $0.id == part.room }) else { return false }
            SplitStore.shared.changePart(link) { $0.state = .ready; $0.conflicts = conflicts; $0.sha = nil; $0.fixes = $0.fixCount + 1; $0.sentBack = true }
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
                book.orders[i].runs[j].fixes = book.orders[i].runs[j].fixCount + 1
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

    // Copies the app left for the user (a user hold that is not dismissed: CopyHold.listed), for the inbox here and on the phone:
    // one card per copy (its latest order's state, so an older order's hold does not show beside it). A copy with an order still
    // working in it, in line or being merged by the app, waiting on a passing block or sent back to its AI is not in it. A copy
    // the user pressed Retry or Merge on stays, locked, with its stage (`busy`) until that ends.
    func waiting() -> [CopyWaiting] {
        guard let host, let rooms else { return [] }
        var all: [CopyWaiting] = []
        for chat in host.conversations where chat.coordinatorOf != nil {
            guard let book = rooms.store(coordinator: chat.id)?.book else { continue }
            var roots: [String] = []
            for order in book.orders where order.coordinator == chat.id { for run in order.runs { if let root = run.root, run.branch != nil, !roots.contains(root) { roots.append(root) } } }
            for root in roots {
                let here = book.orders.filter { $0.coordinator == chat.id && $0.runs.contains { $0.root == root && $0.branch != nil } }
                guard here.allSatisfy({ $0.state.ended }), !busyRoot(root), FileManager.default.fileExists(atPath: root) else { continue }
                // The copy's latest order that ended done (the others failed or were stopped and say nothing of the copy).
                guard let order = here.last(where: { o in o.runs.contains { $0.root == root && $0.state == .done } }),
                      let run = order.runs.last(where: { $0.root == root && $0.state == .done }), run.review?.finished != true, run.inLine == nil,
                      let held = run.held, held.listed else { continue }
                all.append(CopyWaiting(source: .order(coordinator: chat.id, id: order.id, run: run.id), room: chat.id,
                                       name: chat.displayTitle() + " · " + order.displayTag() + " " + run.name, why: held.why, at: order.ended ?? order.at, error: failures[Self.cardID(chat.id, order.id, run.id)]))
            }
        }
        for (room, splits) in host.splitRecords where host.conversations.contains(where: { $0.id == room }) {
            for split in splits where !split.closed {
                for part in split.parts where !part.removed && part.state != .merged && part.review?.finished != true && part.tree != nil {
                    guard let held = part.held, held.listed, let tree = part.tree, !busyRoot(tree.path) else { continue }
                    let link = SubRoomLink(room: room, split: split.id, n: part.n)
                    all.append(CopyWaiting(source: .part(link), room: room,
                                           name: host.conversation(room).displayTitle() + L(" · 하위방 \(part.n)", " · sub-room \(part.n)"), why: held.why,
                                           at: part.finished ?? split.created, error: failures[CopyWaiting(source: .part(link), room: room, name: "", why: "", at: Date()).id]))
                }
            }
        }
        for (path, card) in pressed.sorted(by: { $0.key < $1.key }) where working(path) && !all.contains(where: { $0.id == card.id }) {
            var busy = card
            busy.busy = rooms.mergeJobs[path].map { $0.waiting ?? $0.line() } ?? L("합치는 중…", "Merging…")
            busy.error = nil
            all.append(busy)
        }
        return all
    }
    // The app has the copy in line, merging or waiting on a passing block, or the user's press on it is still under way.
    private func busyRoot(_ root: String) -> Bool { working(root) || pressed[root] != nil }
    private static func cardID(_ coordinator: UUID, _ id: Int, _ run: UUID) -> UUID { CopyWaiting(source: .order(coordinator: coordinator, id: id, run: run), room: coordinator, name: "", why: "", at: Date()).id }

    // Retry on a card: the app's own sequence (latest main, the full test, the merge) for that copy. nil: started, and the card
    // stays locked with its stage; else why not. What it ends in: pressedEnded.
    func retry(card item: CopyWaiting) -> String? {
        failures[item.id] = nil
        if let why = retry(item) { return why }
        if let path = path(item.source), working(path) { pressed[path] = item; rooms?.objectWillChange.send() }
        return nil
    }
    private func path(_ source: Source) -> String? { place(source)?.1.path }

    // What a pressed card's job ended in: merged (a line that says so, with Undo), sent back to its AI, or held again (red on the
    // card; when the hold is no longer the user's, the inbox panel's notice says it).
    private func pressedEnded(_ card: CopyWaiting, _ job: Job, _ outcome: Outcome, _ note: (text: String, failed: Bool)?) {
        switch outcome {
        case .merged(let sha): InboxDetails.shared.merged = MergedNote(name: card.name, sha: sha, source: card.source)
        case .nothing: InboxDetails.shared.notice = L("합칠 커밋이 없어요. 이미 main에 있어요.", "Nothing to merge: it is already in main.") + " " + card.name
        case .sendBack, .held:
            guard let note else { break }
            if note.failed, listed(card.source) { failures[card.id] = note.text }
            else { InboxDetails.shared.notice = card.name + " · " + note.text }
        }
        rooms?.objectWillChange.send()
    }
    private func listed(_ source: Source) -> Bool { waiting().contains { $0.source == source } }

    // "Remove from inbox": the card goes, the copy, its branch and its hold stay (copy_retry and Retry still work on it).
    func dismiss(_ item: CopyWaiting) {
        failures[item.id] = nil
        switch item.source {
        case .order(let coordinator, _, _):
            guard let root = place(item.source)?.1.path else { return }
            try? rooms?.store(coordinator: coordinator)?.update { book in
                for i in book.orders.indices { for j in book.orders[i].runs.indices where book.orders[i].runs[j].root == root { book.orders[i].runs[j].held?.dismissed = true } }
            }
        case .part(let link): SplitStore.shared.changePart(link) { $0.held?.dismissed = true }
        }
        rooms?.objectWillChange.send()
    }

    // Merge without the test (the card's menu, after a confirmation; the phone's too): as the copy's own Merge, on what it holds
    // now, with no test and no line. Refused at once (nil: started) when it cannot go; a later failure is the card's red line.
    func mergeUntested(_ item: CopyWaiting) -> String? {
        guard let host, let (project, tree, owned) = place(item.source) else { return L("사본을 찾지 못했어요.", "The copy was not found.") }
        guard !working(tree.path) else { return L("자동으로 합치는 중이에요.", "It is being merged automatically.") }
        if busy(item.source, tree) { return L("AI가 아직 이 사본에서 작업 중이에요. 끝난 뒤 다시 눌러 주세요.", "An AI is still working in this copy. Press Merge again when it is done.") }
        let review: SubWork.Review
        do { review = try SubWork.review(project, tree) } catch { return error.localizedDescription }
        if review.dirty { return L("사본에 커밋하지 않은 변경이 있어 아직 합칠 수 없어요. 그 사본의 AI가 커밋한 뒤 다시 눌러 주세요.",
                                   "The copy has uncommitted changes, so it cannot be merged yet. Have its AI commit them, then press Merge again.") }
        if review.commits.isEmpty {   // not a failure: recorded as already in main, so the card closes
            record(item.source, tree: tree, .alreadyInMain)
            return L("합칠 커밋이 없어요. 이미 main에 있어요.", "Nothing to merge: it is already in main.")
        }
        // Counted as a merge job only once it passes, so a refused press leaves nothing in line (OpenRooms.mergeJobs).
        failures[item.id] = nil
        begin(item.source, project, tree, phase: .merging)
        pressed[tree.path] = item
        rooms?.objectWillChange.send()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var why: String?, merged: SubWork.Merge?
            do {
                merged = try SubWork.mergeReviewed(project, tree, review: review, owned: owned)
                if merged?.merged == nil { why = L("충돌 파일: ", "Conflicting files: ") + (merged?.conflicts ?? []).joined(separator: ", ") }
            } catch { why = error.localizedDescription }
            DispatchQueue.main.async {
                guard let self else { return }
                self.end(tree.path)
                self.pressed[tree.path] = nil
                if let why {
                    self.hold(item.source, CopyHold(.user, why))
                    self.failures[item.id] = why
                } else if let sha = merged?.merged {
                    try? CopyReviewRecord(discussion: host).record(.merged(sha), for: Self.target(item.source, tree: tree), merge: merged)
                    InboxDetails.shared.merged = MergedNote(name: item.name, sha: sha, source: item.source)
                    self.tell(item.source)   // the coordinator hears it, so its push can follow
                }
                self.rooms?.objectWillChange.send()
            }
        }
        return nil
    }

    // copy_retry (the coordinator) and the inbox's retry: the app's own sequence again for the copy order `id` worked in (latest
    // main, the full test from the start, the merge; never a merge without it), the holds of every run there cleared. It goes
    // with that copy's last order that ended done; an AI never merges it. nil: in line; else why not.
    func retry(_ store: OrderStore, _ id: Int) -> String? {
        guard enabled else { return L("설정에서 자동 합치기가 꺼져 있어요. 사용자가 카드에서 합쳐요.", "Automatic merging is off in Settings; the user merges on the card.") }
        guard let order = store.book.order(id), let root = order.runs.first(where: { $0.branch != nil })?.root else {
            return L("\(RoomOrder.tag(id))은 사본에서 일한 주문이 아니에요.", "Order \(RoomOrder.tag(id)) did not work in a copy.")
        }
        let here = store.book.orders.filter { $0.runs.contains { $0.root == root } }
        if working(root) { return L("그 사본은 이미 줄에 있거나 합치는 중이에요.", "That copy is in line or being merged already.") }
        if let open = here.first(where: { !$0.state.ended }) { return L("\(RoomOrder.tag(open.id))이 아직 그 사본에서 일해요. 끝나면 앱이 합쳐요.", "Order \(RoomOrder.tag(open.id)) still works in that copy; the app merges it when it ends.") }
        if let decided = here.flatMap(\.runs).first(where: { $0.root == root && $0.review?.finished == true })?.review {
            return L("그 사본은 이미 정해졌어요: ", "That copy was decided already: ") + decided.label
        }
        guard let last = here.last(where: { o in o.state == .done && o.runs.contains { $0.root == root && $0.state == .done } }) else {
            return L("그 사본에서 done으로 끝난 주문이 없어요.", "No order in that copy ended done.")
        }
        try? store.update { book in
            for i in book.orders.indices { for j in book.orders[i].runs.indices where book.orders[i].runs[j].root == root { book.orders[i].runs[j].held = nil } }
        }
        let found = jobs(store, last.id)
        if found.waits { return L("그 사본에서 먼저 할 주문이 있어요. 그 주문이 끝나면 앱이 합쳐요.", "An order goes on in that copy first; the app merges it when that ends.") }
        guard !found.jobs.isEmpty else {
            return store.book.order(last.id)?.runs.compactMap(\.held).first.map { L("시작하지 않았어요: ", "Not started: ") + $0.why }
                ?? L("시작하지 않았어요: 사본을 찾지 못했어요.", "Not started: the copy was not found.")
        }
        found.jobs.forEach(start)
        return nil
    }
    // The same for an inbox row, an order's copy or a sub-room part.
    func retry(_ item: CopyWaiting) -> String? {
        switch item.source {
        case .order(let coordinator, let id, _):
            guard let store = rooms?.store(coordinator: coordinator) else { return L("사본을 찾지 못했어요.", "The copy was not found.") }
            return retry(store, id)
        case .part(let link):
            guard enabled else { return L("설정에서 자동 합치기가 꺼져 있어요.", "Automatic merging is off in Settings.") }
            guard let tree = place(item.source)?.1, !working(tree.path) else { return L("사본을 찾지 못했거나 이미 합치는 중이에요.", "The copy was not found or is being merged already.") }
            SplitStore.shared.changePart(link) { $0.held = nil }
            partReported(link)
            return working(tree.path) ? nil : SplitStore.shared.split(link.room, link.split)?.parts.first { $0.n == link.n }?.held.map { L("시작하지 않았어요: ", "Not started: ") + $0.why }
                ?? L("시작하지 않았어요: 하위방이 아직 일하거나 보고하지 않았어요.", "Not started: the sub-room still works or has not reported.")
        }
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

// Why the app did not merge a copy by itself, on an order's run or a sub-room part (`held`). Its kind says who goes on:
// wait (A) the app itself, fix (B) the copy's AI or the coordinator, user (C) only the user, the one kind the inbox shows.
// Records from before the kinds held only the reason (a string): read as the user's, as they were shown.
struct CopyHold: Codable, Equatable {
    enum Kind: String, Codable { case wait = "A", fix = "B", user = "C" }
    var kind: Kind
    var why: String
    var attempts = 0            // the copy's fixes when it was held (CopyAutoMerge.fixLimit)
    var dismissed = false       // the user took its card out of the inbox; the copy and the hold stay (a new hold shows again)
    init(_ kind: Kind, _ why: String, attempts: Int = 0) { self.kind = kind; self.why = why; self.attempts = attempts }
    private enum CodingKeys: String, CodingKey { case kind, why, attempts, dismissed }
    init(from decoder: Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) { self.init(.user, text); return }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A kind from a newer app is the user's: nothing is merged on a guess.
        self.init((try? c.decode(Kind.self, forKey: .kind)) ?? .user, try c.decode(String.self, forKey: .why), attempts: (try? c.decode(Int.self, forKey: .attempts)) ?? 0)
        dismissed = (try? c.decode(Bool.self, forKey: .dismissed)) ?? false
    }
    var forUser: Bool { kind == .user }
    // What the inbox and the phone show: the user's, and not taken out.
    var listed: Bool { forUser && !dismissed }

    // The kind of a reason the sequence gave (CopyAutoMerge.steps, SubWork), read in both languages from its first line (a failed
    // test's output follows it and may say anything); anything not known is the user's.
    static func kind(_ why: String) -> Kind {
        let head = why.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        func has(_ pairs: [(String, String)]) -> Bool { pairs.contains { head.contains($0.0) || head.contains($0.1) } }
        if has(fixes) || mainSide(head) { return .fix }
        if has(waits) || head.contains("index.lock") || ProjectWork.isBusy(head) { return .wait }
        return .user
    }
    // What the coordinator fixes in the main folder, not the copy's AI.
    static func mainSide(_ why: String) -> Bool { why.contains("메인 작업 폴더에 커밋하지 않은 변경이 있어") || why.contains("The main work tree has uncommitted changes") }
    private static let waits = [
        ("다른 작업이 main 폴더를 쓰고 있어요", "Another job is writing the main folder"),
        ("main이나 사본에서 작업이 돌고 있어요", "A job is running in main or in the copy"),
        ("사본에서 작업 중이에요", "A job is running in the copy"),
        ("하위방이 아직 이 작업 폴더를 쓰고 있어요", "The sub-room is still writing its work tree"),
        ("테스트하는 동안 사본이 바뀌었어요", "The copy changed while it was tested"),
        ("테스트하는 동안 main이 또 바뀌었어요", "Main moved again while the copy was tested"),
        ("사본이나 main이 바뀌었어요", "The copy or main changed"),
    ]
    private static let fixes = [
        ("테스트가 실패했어요", "The test failed"),
        ("첫 실행에서 끝나지 않은 나머지 테스트가 실패했어요", "tests that had not finished in the first run failed"),
        ("사본에 커밋하지 않은 변경이 있어요", "The copy has uncommitted changes"),
        ("맡은 범위 밖 파일을 바꿨어요", "It changed files outside its part"),
        ("최신 main과의 충돌이 풀리지 않았어요", "Conflicts with the latest main were not resolved"),
    ]

    // One line for the coordinator's brief (OpenRooms.result, a split's parts).
    func brief(_ limit: Int) -> String {
        let reason = OpenRoomBrief.line(why, limit)
        switch kind {
        case .wait: return "not merged yet: the app waits and tries again by itself: " + reason
        case .fix: return "not merged automatically (fix \(attempts) of \(CopyAutoMerge.fixLimit)); an AI can fix it: " + reason
            + ". Order the fix (in this copy with where: #N of this order, or in the main folder for main's own changes), then copy_retry(order)"
        case .user: return "not merged automatically; only the user decides (its card): " + reason
        }
    }
}

// A copy the app left for the user (CopyAutoMerge.held): one inbox row with Merge.
struct CopyWaiting: Equatable {
    let source: CopyAutoMerge.Source
    let room: UUID          // the coordinator chat or the split's main room
    let name: String, why: String, at: Date
    var error: String? = nil   // why the last Retry or Merge on it ended held (red on the card)
    var busy: String? = nil    // the app works on it after a press: the stage (the card is locked)
    var id: UUID {
        switch source {
        case .order(let coordinator, let id, let run): return Inbox.uuid("copy.\(coordinator.uuidString).\(id).\(run.uuidString)")
        case .part(let link): return Inbox.uuid("copy.\(link.room.uuidString).\(link.split).\(link.n)")
        }
    }
}

// The line after a merge from the inbox: "Merged into main · <sha> · Undo" (InboxDetails.merged).
struct MergedNote: Equatable {
    let name: String, sha: String
    let source: CopyAutoMerge.Source
}
