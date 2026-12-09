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
        // The board's sources, the sources of routines that are on, and every added source that is on.
        var wanted = Set(s.synced)
        for routine in s.routineList where routine.on { wanted.formUnion(routine.sources.compactMap(AssistantSource.init(rawValue:))) }
        let feeds = Dictionary(s.feedList.map { ($0.source, $0) }, uniquingKeysWith: { a, _ in a })
        wanted.formUnion(feeds.values.filter(\.on).map(\.source))
        for source in s.allSources where wanted.contains(source) && !syncing.contains(source) {
            if source.feedID != nil && feeds[source]?.on != true { continue }
            // Not readable now (no AI Face, the server gone or off): no read, no failure; it starts again once ready.
            guard store.sourceState(source, s).isReady else { continue }
            let minutes = syncMinutes(source, s)
            if let last = lastSync[source], at.timeIntervalSince(last) < Double(minutes) * 60 { continue }
            lastSync[source] = at
            syncing.insert(source)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let result = readSource(source, s, at)
                DispatchQueue.main.async { self?.synced(source, result) }
            }
        }
    }

    // How often a source is read (the user's periods inside the app's limits).
    func syncMinutes(_ source: AssistantSource, _ s: AssistantSettings) -> Int {
        switch source {
        case .calendar: return AssistantLimits.calendarMinutes
        case .mail: return min(max(s.mailMinutes, AssistantLimits.mailMinutes.lowerBound), AssistantLimits.mailMinutes.upperBound)
        case .todo: return 5
        case .messages, .kakao: return 30
        default: return source.faceSource?.minutes ?? source.feedID.flatMap(s.feed)?.every ?? 30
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
        let room = UUID()
        if engine != nil { store.changeBudget(now: at) { $0.digests = ($0.digests ?? 0) + 1 } }
        let waited = store.openLedger.filter { $0.kind == .waitingOn }.map(\.who)
        let prompt = AssistantDigest.prompt(changes: batch, facts: store.currentFacts(at: at), important: settings.important, waited: waited, now: at)
        var record: AssistantRun?
        if settings.logsActivity {
            var run = AssistantRun(id: room.uuidString, kind: .digest, started: at, trigger: "digest",
                                   reason: L("바뀐 줄 \(batch.count)개", "\(batch.count) changed lines"))
            run.engine = engine.map(Self.label) ?? L("로컬 모델", "Local model")
            run.tainted = batch.contains { $0.source != .todo && (($0.source.feedID == nil && $0.source.faceID == nil) || $0.source.outside(in: settings)) }
            run.changes = batch.prefix(60).map { String("\($0.change) [\($0.source.rawValue)] \($0.text)".prefix(300)) }
            run.reads = Dictionary(grouping: batch, by: \.source).sorted { $0.key.rawValue < $1.key.rawValue }
                .map { "\($0.key.title) · " + L("\($0.value.count)줄", "\($0.value.count) lines") }
            run.promptBytes = prompt.utf8.count
            store.saveRun(run, prompt: prompt)
            record = run
        }
        let saved = record
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let answer = runDigest(prompt, engine)
            DispatchQueue.main.async { self?.digested(batch, answer: answer, engine: engine, record: saved) }
        }
    }

    func digested(_ batch: [SourceChange], answer: String?, engine: Account?, record: AssistantRun? = nil) {
        digesting = false
        let at = now()
        guard running else {
            endRun(record, at: at) { $0.outcome = .failed; $0.why = L("비서가 멈춰 결과를 받지 않았어.", "The assistant stopped before the result.") }
            return
        }
        let who = engine.map(Self.label) ?? L("로컬 모델", "Local model")
        guard let answer, let result = AssistantDigest.parse(answer) else {
            // A failed or malformed digest decides nothing: the user's watch rules sort this batch.
            endRun(record, at: at) { run in
                run.outcome = .failed; run.answer = answer.map { AssistantRun.capped($0) }
                run.why = answer == nil ? L("답이 없어.", "No answer.") : L("답을 읽지 못해 단어 규칙으로 정리함.", "Unreadable answer; sorted by word rules.")
            }
            store.audit(["digest": "failed", "engine": who, "lines": batch.count])
            sortByRules(batch)
            store.takeChanges(batch)
            return
        }
        let added = AssistantDigest.apply(result, changes: batch, store: store, now: at)
        store.takeChanges(batch)
        store.audit(["digest": "ok", "engine": who, "lines": batch.count, "facts": added.count, "notify": result.notify])
        endRun(record, at: at) { run in
            run.outcome = .digest; run.answer = AssistantRun.capped(answer); run.why = result.why.isEmpty ? nil : result.why
            run.facts = added.map { "\($0.subject): \($0.text)" }
            if result.notify { run.why = (run.why.map { $0 + " · " } ?? "") + L("알릴 만하다고 봄", "judged worth telling") }
        }
        store.dayLine(L("소화(\(who)): 바뀐 줄 \(batch.count)개, 기억 \(added.count)개", "Digest (\(who)): \(batch.count) changed lines, \(added.count) facts")
                      + (result.why.isEmpty ? "" : " — " + result.why))
        refreshBoard(at)
        // The "on a change" routines whose sources these lines are from: one whose words a line has always wakes; one without
        // words wakes when the digest says the change matters. Only its own lines go to its turn (new and gone: a cancelled
        // or moved event is both).
        for routine in changeRoutines {
            let mine = batch.filter { routine.watches($0.source) }
            let hits = mine.filter { routine.matches($0.text) }
            let wake = !hits.isEmpty ? hits : result.notify ? mine : []
            fire(routine, wake, reason: !hits.isEmpty ? L("조건에 맞음", "Matches its words") : result.why.isEmpty ? L("중요한 변화", "A change that matters") : result.why)
        }
        pump()
    }

    var changeRoutines: [AssistantRoutine] { settings.routineList.filter { $0.on && $0.when == .change } }

    private func fire(_ routine: AssistantRoutine, _ lines: [SourceChange], reason: String) {
        guard !lines.isEmpty, !queue.contains(where: { $0.routine == routine.id }) else { return }
        let s = settings
        // Changed lines are outside writing, the calendar's too (invitations), unless all come from the user's own pages (an added
        // source the user marked, or an AI Face source AI Face marks "own").
        var trigger = AssistantTrigger(kind: .change, reason: routine.name + " · " + reason,
                                       payload: lines.prefix(12).map { "\($0.change) [\(s.title(of: $0.source))] \($0.text)" }.joined(separator: "\n"),
                                       tainted: lines.contains { ($0.source.feedID == nil && $0.source.faceID == nil) || $0.source.outside(in: s) })
        trigger.routine = routine.id; trigger.instructions = routine.instructions; trigger.made = now()
        queue.append(trigger)
    }

    // Without a digest: a change routine's words, a new line naming an important sender or word or someone the ledger
    // waits on, and a change to today's or tomorrow's calendar wake the routines that watch those sources; the rest is a line.
    func sortByRules(_ batch: [SourceChange]) {
        let important = settings.important.map { $0.lowercased() }.filter { $0.count >= 2 }
        let waited = store.openLedger.filter { $0.kind == .waitingOn }.map { $0.who.lowercased() }.filter { $0.count >= 3 }
        let at = now(), start = Calendar.current.startOfDay(for: at), end = start.addingTimeInterval(2 * 86_400)
        func matters(_ change: SourceChange) -> Bool {
            if change.source == .calendar { return AssistantSources.date(in: change.text, now: at).map { $0 >= start && $0 < end } ?? false }
            let lower = change.text.lowercased()
            return change.change == "+" && change.source.outside(in: settings) && (important.contains(where: lower.contains) || waited.contains(where: lower.contains))
        }
        var woke = false
        for routine in changeRoutines {
            let hits = batch.filter { routine.watches($0.source) && (routine.matches($0.text) || matters($0)) }
            if !hits.isEmpty { woke = true }
            fire(routine, hits, reason: L("규칙에 맞음", "Matches the rules"))
        }
        let newMail = batch.filter { $0.source == .mail && $0.change == "+" }.count
        if newMail > 0 && !woke { store.dayLine(L("새 메일 \(newMail)통, 알릴 것 없음", "\(newMail) new mail, nothing to tell")) }
        pump()
    }
}

extension AssistantRoutine {
    func watches(_ source: AssistantSource) -> Bool { sources.contains(source.rawValue) }
    func matches(_ text: String) -> Bool { let lower = text.lowercased(); return words.contains(where: lower.contains) }
}
