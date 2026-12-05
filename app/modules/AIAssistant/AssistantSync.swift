import Foundation
import AIAccounts
import AILocalization

// Reading and remembering are apart from waking: the app reads its sources on its own clock (no AI, no quota), keeps
// snapshots, and a digest with no tools turns what changed into facts. Only what the digest (or, without one, the
// user's own watch rules) says matters wakes a real turn, inside the day's limit.
extension AssistantCenter {
    func syncSources(_ at: Date) {
        guard let readSource else { return }
        let s = settings
        var wanted = Set(s.synced)
        if s.mailWatch { wanted.insert(.mail) }
        if s.calendarWatch == true { wanted.insert(.calendar) }
        for source in AssistantSource.allCases where wanted.contains(source) && !syncing.contains(source) {
            let minutes: Int
            switch source {
            case .calendar: minutes = AssistantLimits.calendarMinutes
            case .mail: minutes = min(max(s.mailMinutes, AssistantLimits.mailMinutes.lowerBound), AssistantLimits.mailMinutes.upperBound)
            case .notion:
                guard s.meetingNotesSource != nil || s.todoSource != nil else { continue }
                minutes = min(max(s.notionEvery, AssistantLimits.notionMinutes.lowerBound), AssistantLimits.notionMinutes.upperBound)
            case .todo: minutes = 5
            case .messages: minutes = 30
            }
            if let last = lastSync[source], at.timeIntervalSince(last) < Double(minutes) * 60 { continue }
            lastSync[source] = at
            syncing.insert(source)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let result = readSource(source, s, at)
                DispatchQueue.main.async { self?.synced(source, result) }
            }
        }
    }

    func synced(_ source: AssistantSource, _ result: Result<[SourceItem], AssistantFailure>) {
        syncing.remove(source)
        guard running else { return }
        let at = now()
        switch result {
        case .success(let items): store.applySync(source, items: items, now: at)
        case .failure(.failed(let why)): store.applySync(source, items: nil, error: why, now: at)
        case .failure(.noEngine): store.applySync(source, items: nil, error: L("연결 안 됨", "not connected"), now: at)
        }
        refreshBoard(at)
        checkDigest(at)
    }

    // Sync now (the window's button), whatever the clock says.
    public func syncNow() {
        lastSync.removeAll()
        guard running else { return }
        syncSources(now())
    }

    public func refreshBoard(_ at: Date) {
        let body = AssistantBoard.build(store: store, settings: settings, now: at)
        store.saveBoard(body)
        if Thread.isMainThread { if body != board { board = body } } else { DispatchQueue.main.async { self.board = body } }
    }

    // One digest at a time, at most every 5 minutes, on the changes waiting in digest.json.
    func checkDigest(_ at: Date) {
        guard !digesting, running, persona.setupDone else { return }
        let pending = store.pendingChanges
        guard !pending.isEmpty else { return }
        if let last = lastDigest, at.timeIntervalSince(last) < 300 { return }
        let batch = Array(pending.prefix(AssistantLimits.digestItems))
        let mode = settings.digestMode
        var engine: Account?? = nil      // .some(nil): the local model, .some(account): a cloud one
        if runDigest != nil {
            if (mode == "auto" || mode == "local"), hasLocalModel() { engine = .some(nil) }
            else if mode == "auto" || mode == "cloud", (store.budget(now: at).digests ?? 0) < settings.cloudDigests, let account = pick(.background) {
                engine = .some(account)
            }
        }
        guard let engine, let runDigest else {
            sortByRules(batch)
            store.takeChanges(batch)
            return
        }
        digesting = true
        lastDigest = at
        if engine != nil { store.changeBudget(now: at) { $0.digests = ($0.digests ?? 0) + 1 } }
        let waited = store.openLedger.filter { $0.kind == .waitingOn }.map(\.who)
        let prompt = AssistantDigest.prompt(changes: batch, facts: store.currentFacts(at: at), important: settings.important, waited: waited, now: at)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let answer = runDigest(prompt, engine)
            DispatchQueue.main.async { self?.digested(batch, answer: answer, engine: engine) }
        }
    }

    func digested(_ batch: [SourceChange], answer: String?, engine: Account?) {
        digesting = false
        guard running else { return }
        let at = now()
        let who = engine.map(Self.label) ?? L("로컬 모델", "Local model")
        guard let answer, let result = AssistantDigest.parse(answer) else {
            // A failed or malformed digest decides nothing: the user's watch rules sort this batch.
            store.audit(["digest": "failed", "engine": who, "lines": batch.count])
            sortByRules(batch)
            store.takeChanges(batch)
            return
        }
        let added = AssistantDigest.apply(result, changes: batch, store: store, now: at)
        store.takeChanges(batch)
        store.audit(["digest": "ok", "engine": who, "lines": batch.count, "facts": added.count, "notify": result.notify])
        store.dayLine(L("소화(\(who)): 바뀐 줄 \(batch.count)개, 기억 \(added.count)개", "Digest (\(who)): \(batch.count) changed lines, \(added.count) facts")
                      + (result.why.isEmpty ? "" : " — " + result.why))
        refreshBoard(at)
        // Only the lines of watched sources go to the turn (new and gone: a cancelled or moved event is both).
        let watched = batch.filter(isWatched)
        if result.notify, !watched.isEmpty, !queue.contains(where: { $0.kind == .change }) {
            let lines = watched.prefix(12).map { "\($0.change) [\($0.source.rawValue)] \($0.text)" }
            queue.append(AssistantTrigger(kind: .change, reason: result.why.isEmpty ? L("중요한 변화", "A change that matters") : result.why,
                                          payload: lines.joined(separator: "\n"), tainted: true))
            pump()
        }
    }

    // Whether the user asked to hear about this kind of change (the watch switches); TODOs have their own event.
    // Mail watching covers the other writing from people too (Notion pages, messages).
    func isWatched(_ change: SourceChange) -> Bool {
        switch change.source {
        case .mail, .notion, .messages: return settings.mailWatch
        case .calendar: return settings.calendarWatch == true
        case .todo: return false
        }
    }

    // Without a digest: new mail from an important sender or someone the ledger waits on wakes the assistant (as
    // outside writing); a change to today's or tomorrow's calendar does when calendar watching is on; the rest is a line.
    func sortByRules(_ batch: [SourceChange]) {
        let newMail = batch.filter { $0.source == .mail && $0.change == "+" }.map(\.text)
        if !newMail.isEmpty {
            let important = settings.important.map { $0.lowercased() }.filter { $0.count >= 2 }
            let waited = store.openLedger.filter { $0.kind == .waitingOn }.map { $0.who.lowercased() }.filter { $0.count >= 3 }
            let matters = newMail.filter { line in let lower = line.lowercased(); return important.contains(where: lower.contains) || waited.contains(where: lower.contains) }
            if settings.mailWatch, !matters.isEmpty, !queue.contains(where: { $0.kind == .mail }) {
                queue.append(AssistantTrigger(kind: .mail, reason: L("중요한 새 메일 \(matters.count)통", "\(matters.count) new mail that matter"),
                                              payload: matters.prefix(10).joined(separator: "\n"), tainted: true))
            } else {
                store.dayLine(L("새 메일 \(newMail.count)통, 알릴 것 없음", "\(newMail.count) new mail, nothing to tell"))
            }
        }
        let at = now(), start = Calendar.current.startOfDay(for: at), end = start.addingTimeInterval(2 * 86_400)
        let soon = batch.filter { $0.source == .calendar }.filter { change in
            AssistantSources.date(in: change.text, now: at).map { $0 >= start && $0 < end } ?? false
        }
        if settings.calendarWatch == true, !soon.isEmpty, !queue.contains(where: { $0.kind == .calendar }) {
            queue.append(AssistantTrigger(kind: .calendar, reason: "Calendar change",
                                          payload: String(soon.map { "\($0.change) \($0.text)" }.joined(separator: "\n").prefix(2000)), tainted: true))
        }
        pump()
    }

    // MARK: the night (sleep-time) — what the app does itself before the night turn: subjects with disagreeing current
    // facts and progress nobody mentioned for 30 days, which the turn then settles or asks about in the morning.
    func memoryQuestions(now at: Date = Date()) -> (conflicts: [String], stale: [String]) {
        let current = store.currentFacts(at: at).filter { [.progress, .status, .decision].contains($0.kind) }
        let conflicts = Dictionary(grouping: current, by: { $0.subject.lowercased() + "|" + $0.kind.rawValue }).values
            .filter { $0.count > 1 && Set($0.map(\.text)).count > 1 }
            .map { group in group.map { "\($0.id) \($0.subject): \($0.text) (\($0.source), \(AssistantContext.stamp($0.saidAt)))" }.joined(separator: " / ") }
        let stale = current.filter { $0.kind == .progress && at.timeIntervalSince($0.saidAt) > 30 * 86_400 }
            .map { "\($0.id) \($0.subject): \($0.text) (\(AssistantContext.stamp($0.saidAt)))" }
        return (Array(conflicts.prefix(8)), Array(stale.prefix(8)))
    }
}
